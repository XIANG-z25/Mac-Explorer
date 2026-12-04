// Read-only MTP bridge. Device writes and deletes are deliberately not exposed.
//
// `devices` prints the attached devices and exits. `serve <device>` keeps one USB
// session open for a browser window: it reads one JSON request per line on stdin and
// writes one JSON message per line on stdout. Closing stdin ends the session.
#import <Foundation/Foundation.h>
#include <libmtp.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#include <errno.h>
#include <string.h>
#include <signal.h>
#include <pthread.h>
#include <time.h>

enum { maximumItems = 100000, smallFolder = 3000, maximumThumbnail = 4 * 1024 * 1024 };

static int jsonOutput = -1;
static BOOL outputBroken = NO;

static NSString *text(const char *value) {
  return value ? [NSString stringWithUTF8String:value] ?: @"MTP" : @"MTP";
}
static NSString *optionalText(const char *value) {
  if (!value || !*value) return nil;
  NSString *result = [[NSString stringWithUTF8String:value] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  return result.length ? result : nil;
}
static NSString *token(LIBMTP_raw_device_t *raw) {
  return [NSString stringWithFormat:@"%u-%u-%u-%u", raw->bus_location, raw->devnum,
    raw->device_entry.vendor_id, raw->device_entry.product_id];
}
static double now(void) {
  struct timespec value;
  clock_gettime(CLOCK_MONOTONIC, &value);
  return value.tv_sec + value.tv_nsec / 1e9;
}
static NSDictionary *itemJSON(LIBMTP_file_t *file, BOOL details) {
  BOOL directory = file->filetype == LIBMTP_FILETYPE_FOLDER;
  NSMutableDictionary *item = [@{@"id":@(file->item_id), @"name":text(file->filename),
    @"directory":directory ? @YES : @NO} mutableCopy];
  if (details && !directory) item[@"size"] = @(file->filesize);
  if (details && file->modificationdate > 0) item[@"modified"] = @((int64_t)file->modificationdate);
  return item;
}
static void freeFiles(LIBMTP_file_t *file) {
  while (file) { LIBMTP_file_t *next = file->next; LIBMTP_destroy_file_t(file); file = next; }
}
static NSUInteger countFiles(LIBMTP_file_t *file) {
  NSUInteger count = 0;
  for (; file; file = file->next) count++;
  return count;
}
// Device names must stay a single local path component.
static BOOL validName(const char *name) {
  if (!name) return NO;
  size_t length = strlen(name);
  return length > 0 && length <= 255 && strcmp(name, ".") != 0 && strcmp(name, "..") != 0 && !strchr(name, '/');
}
static BOOL writeAll(int fd, const void *bytes, size_t length) {
  const uint8_t *cursor = bytes;
  while (length) {
    ssize_t written = write(fd, cursor, length);
    if (written < 0 && errno == EINTR) continue;
    if (written <= 0) return NO;
    cursor += written; length -= (size_t)written;
  }
  return YES;
}
static void emit(NSDictionary *message) {
  @autoreleasepool {
    if (outputBroken) return;
    NSMutableData *line = [[NSJSONSerialization dataWithJSONObject:message options:0 error:NULL] mutableCopy];
    if (!line) return;
    [line appendBytes:"\n" length:1];
    if (!writeAll(jsonOutput, line.bytes, line.length)) outputBroken = YES;
  }
}

#pragma mark Requests

// The reader thread queues requests and records cancellations; the main thread owns
// the device and handles one request at a time.
static NSCondition *condition;
static NSMutableArray<NSDictionary *> *queue;
static NSMutableSet<NSNumber *> *cancelled;
static BOOL inputClosed = NO;

static void *readRequests(void *unused) {
  (void)unused;
  char *line = NULL;
  size_t capacity = 0;
  ssize_t length;
  while ((length = getline(&line, &capacity, stdin)) > 0) {
    @autoreleasepool {
      if (length > 64 * 1024) continue;
      NSData *data = [NSData dataWithBytes:line length:(NSUInteger)length];
      NSDictionary *request = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
      if (![request isKindOfClass:NSDictionary.class] || ![request[@"id"] isKindOfClass:NSNumber.class]) continue;
      [condition lock];
      if ([request[@"op"] isEqual:@"cancel"]) {
        if ([request[@"target"] isKindOfClass:NSNumber.class]) [cancelled addObject:request[@"target"]];
      } else {
        [queue addObject:request];
      }
      [condition broadcast];
      [condition unlock];
    }
  }
  free(line);
  [condition lock];
  inputClosed = YES;
  [condition broadcast];
  [condition unlock];
  return NULL;
}
static BOOL isCancelled(NSNumber *identifier) {
  [condition lock];
  BOOL result = inputClosed || [cancelled containsObject:identifier];
  [condition unlock];
  return result;
}
static void forget(NSNumber *identifier) {
  [condition lock];
  [cancelled removeObject:identifier];
  [condition unlock];
}
// Waits for the next request, or returns the next queued non-save request without
// waiting while a save is in progress. Returns nil once stdin is closed.
static NSDictionary *nextRequest(BOOL interleaved) {
  [condition lock];
  NSDictionary *found = nil;
  while (!found) {
    for (NSDictionary *request in queue) {
      if (!interleaved || ![request[@"op"] isEqual:@"save"]) { found = request; break; }
    }
    if (found) { [queue removeObject:found]; break; }
    if (interleaved || inputClosed) break;
    [condition wait];
  }
  [condition unlock];
  return found;
}
static uint64_t field(NSDictionary *request, NSString *key, uint64_t maximum) {
  NSNumber *value = request[key];
  if (![value isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)value) != CFNumberGetTypeID()) @throw @"invalidRequest";
  double number = value.doubleValue;
  if (number < 0 || number > (double)maximum || number != floor(number)) @throw @"invalidRequest";
  return value.unsignedLongLongValue;
}

#pragma mark Listing

// Batched listing with the original per-object listing as the fallback for devices
// that refuse GetObjectPropList or answer incompletely.
static LIBMTP_file_t *children(LIBMTP_mtpdevice_t *device, uint32_t storage, uint32_t parent, int fields, BOOL *batched) {
  LIBMTP_file_t *files = NULL;
  if (LIBMTP_Get_Children_Batched(device, storage, parent, fields, &files) == 0) {
    if (batched) *batched = YES;
    return files;
  }
  if (batched) *batched = NO;
  LIBMTP_Clear_Errorstack(device);
  files = LIBMTP_Get_Files_And_Folders(device, storage, parent);
  if (LIBMTP_Get_Errorstack(device)) {
    LIBMTP_Clear_Errorstack(device);
    freeFiles(files);
    @throw @"readUnavailable";
  }
  for (LIBMTP_file_t *file = files; file; file = file->next) {
    // The per-object path reports each object's storage; keep the requested one.
    if (file->filetype != LIBMTP_FILETYPE_FOLDER && file->storage_id != storage) { freeFiles(files); @throw @"readUnavailable"; }
  }
  return files;
}
static NSDictionary *details(LIBMTP_file_t *files) {
  NSMutableDictionary *result = [NSMutableDictionary dictionary];
  for (LIBMTP_file_t *file = files; file; file = file->next) result[@(file->item_id)] = [NSValue valueWithPointer:file];
  return result;
}
// Large folders return names first ("complete": false); dates and sizes follow with `details`.
static NSDictionary *list(LIBMTP_mtpdevice_t *device, uint32_t storage, uint32_t parent) {
  BOOL batched = NO;
  LIBMTP_file_t *files = children(device, storage, parent, LIBMTP_BATCH_NAMES | LIBMTP_BATCH_TYPES, &batched);
  LIBMTP_file_t *extra = NULL;
  @try {
    NSUInteger count = countFiles(files);
    if (count > maximumItems) @throw @"tooManyItems";
    BOOL complete = !batched;
    if (batched && count <= smallFolder) {
      extra = children(device, storage, parent, LIBMTP_BATCH_TYPES | LIBMTP_BATCH_DATES | LIBMTP_BATCH_SIZES, NULL);
      NSDictionary *found = details(extra);
      complete = YES;
      for (LIBMTP_file_t *file = files; file; file = file->next) {
        LIBMTP_file_t *match = [found[@(file->item_id)] pointerValue];
        if (!match) { complete = NO; continue; }
        file->filesize = match->filesize;
        file->modificationdate = match->modificationdate;
      }
    }
    NSMutableArray *items = [NSMutableArray arrayWithCapacity:count];
    for (LIBMTP_file_t *file = files; file; file = file->next) [items addObject:itemJSON(file, complete)];
    return @{@"items":items, @"complete":@(complete)};
  } @finally {
    freeFiles(files);
    freeFiles(extra);
  }
}
static NSArray *listDetails(LIBMTP_mtpdevice_t *device, uint32_t storage, uint32_t parent) {
  LIBMTP_file_t *files = children(device, storage, parent, LIBMTP_BATCH_TYPES | LIBMTP_BATCH_DATES | LIBMTP_BATCH_SIZES, NULL);
  @try {
    if (countFiles(files) > maximumItems) @throw @"tooManyItems";
    NSMutableArray *result = [NSMutableArray array];
    for (LIBMTP_file_t *file = files; file; file = file->next) {
      BOOL directory = file->filetype == LIBMTP_FILETYPE_FOLDER;
      [result addObject:@[@(file->item_id), directory ? NSNull.null : @(file->filesize),
        file->modificationdate > 0 ? @((int64_t)file->modificationdate) : NSNull.null]];
    }
    return result;
  } @finally {
    freeFiles(files);
  }
}
static NSDictionary *info(LIBMTP_mtpdevice_t *device) {
  char *friendly = LIBMTP_Get_Friendlyname(device), *model = LIBMTP_Get_Modelname(device),
    *maker = LIBMTP_Get_Manufacturername(device);
  NSMutableDictionary *result = [NSMutableDictionary dictionary];
  NSString *name = optionalText(friendly), *modelName = optionalText(model), *makerName = optionalText(maker);
  free(friendly); free(model); free(maker);
  if (name) result[@"name"] = name;
  if (modelName) result[@"model"] = modelName;
  if (makerName) result[@"manufacturer"] = makerName;
  LIBMTP_Clear_Errorstack(device);
  // Android reports no storage while the phone is locked.
  if (LIBMTP_Get_Storage(device, LIBMTP_STORAGE_SORTBY_NOTSORTED) < 0) @throw @"storageUnavailable";
  NSMutableArray *storages = [NSMutableArray array];
  for (LIBMTP_devicestorage_t *s = device->storage; s; s = s->next) {
    [storages addObject:@{@"id":@(s->id), @"name":optionalText(s->StorageDescription) ?: optionalText(s->VolumeIdentifier) ?: @"MTP",
      @"capacity":@(s->MaxCapacity), @"free":@(s->FreeSpaceInBytes)}];
  }
  LIBMTP_Clear_Errorstack(device);
  result[@"storages"] = storages;
  return result;
}
static NSDictionary *thumbnail(LIBMTP_mtpdevice_t *device, uint32_t object) {
  unsigned char *data = NULL;
  unsigned int size = 0;
  int failed = LIBMTP_Get_Thumbnail(device, object, &data, &size);
  LIBMTP_Clear_Errorstack(device);
  if (failed || !data || size == 0 || size > maximumThumbnail) { free(data); @throw @"noThumbnail"; }
  NSData *bytes = [NSData dataWithBytesNoCopy:data length:size freeWhenDone:YES];
  return @{@"data":[bytes base64EncodedStringWithOptions:0]};
}

#pragma mark Saving

typedef struct {
  uint32_t object;
  uint32_t depth;
  BOOL directory;
  uint64_t size;
  char *name;
} SaveNode;

typedef struct {
  SaveNode *nodes;
  size_t count, capacity;
} SavePlan;

static void addNode(SavePlan *plan, uint32_t object, uint32_t depth, BOOL directory, uint64_t size, const char *name) {
  if (plan->count == plan->capacity) {
    size_t capacity = plan->capacity ? plan->capacity * 2 : 64;
    SaveNode *nodes = realloc(plan->nodes, capacity * sizeof(SaveNode));
    if (!nodes) @throw @"readUnavailable";
    plan->nodes = nodes; plan->capacity = capacity;
  }
  char *copy = strdup(name);
  if (!copy) @throw @"readUnavailable";
  plan->nodes[plan->count++] = (SaveNode){object, depth, directory, size, copy};
}
static void freePlan(SavePlan *plan) {
  for (size_t i = 0; i < plan->count; i++) free(plan->nodes[i].name);
  free(plan->nodes);
}
// Reads the whole tree before writing anything, so progress has a total and an
// invalid tree (cycles, unsafe names, too deep or too many items) writes nothing.
static void planTree(LIBMTP_mtpdevice_t *device, uint32_t storage, SavePlan *plan, NSMutableSet<NSNumber *> *visited,
    uint32_t object, BOOL directory, uint64_t size, const char *name, uint32_t depth, NSNumber *request) {
  if (depth >= 128 || !validName(name)) @throw @"invalidTree";
  if ([visited containsObject:@(object)]) @throw @"invalidTree";
  [visited addObject:@(object)];
  if (visited.count > maximumItems) @throw @"tooManyItems";
  addNode(plan, object, depth, directory, size, name);
  if (!directory) return;
  if (isCancelled(request)) @throw @"cancelled";
  LIBMTP_file_t *files = children(device, storage, object, LIBMTP_BATCH_NAMES | LIBMTP_BATCH_TYPES | LIBMTP_BATCH_SIZES, NULL);
  @try {
    for (LIBMTP_file_t *child = files; child; child = child->next) {
      // Same name mapping as listings (missing or non-UTF-8 names become "MTP").
      NS_VALID_UNTIL_END_OF_SCOPE NSString *childName = text(child->filename);
      planTree(device, storage, plan, visited, child->item_id, child->filetype == LIBMTP_FILETYPE_FOLDER,
        child->filesize, childName.UTF8String, depth + 1, request);
    }
  } @finally {
    freeFiles(files);
  }
}

typedef struct {
  __unsafe_unretained NSNumber *request;
  uint64_t base, total, files, totalFiles;
  double last;
} SaveProgress;

static void emitProgress(SaveProgress *progress, uint64_t bytes) {
  emit(@{@"id":progress->request, @"progress":@{@"bytes":@(bytes), @"total":@(progress->total),
    @"files":@(progress->files), @"totalFiles":@(progress->totalFiles)}});
}
static void reportProgress(SaveProgress *progress, uint64_t bytes) {
  double time = now();
  if (time - progress->last >= 0.1) { progress->last = time; emitProgress(progress, bytes); }
}
// Never aborts: Android phones stop answering after a transfer abandoned mid-stream
// until they are reconnected. Without partial reads, cancelling waits for the file.
static int transferProgress(uint64_t const sent, uint64_t const total, void const * const data) {
  (void)total;
  SaveProgress *progress = (SaveProgress *)data;
  reportProgress(progress, progress->base + sent);
  return 0;
}
static void handle(LIBMTP_mtpdevice_t *device, NSDictionary *request);
static BOOL partialReads = NO;
static const uint32_t partialChunk = 8 * 1024 * 1024;

// Whole partial-read transactions, so cancelling and browsing between them leave the
// session usable. Returns 0 when complete, 1 when cancelled, -1 on a read or write error.
static int readInChunks(LIBMTP_mtpdevice_t *device, SaveNode *node, int fd, SaveProgress *progress, BOOL *writeFailed) {
  uint64_t offset = 0;
  while (offset < node->size) {
    if (isCancelled(progress->request)) return 1;
    uint64_t remaining = node->size - offset;
    uint32_t wanted = remaining < partialChunk ? (uint32_t)remaining : partialChunk;
    unsigned char *data = NULL;
    unsigned int length = 0;
    int failed = LIBMTP_GetPartialObject(device, node->object, offset, wanted, &data, &length);
    LIBMTP_Clear_Errorstack(device);
    if (failed || !data || length == 0 || length > wanted) { free(data); return -1; }
    BOOL written = writeAll(fd, data, length);
    free(data);
    if (!written) { *writeFailed = YES; return -1; }
    offset += length;
    reportProgress(progress, progress->base + offset);
    NSDictionary *other;
    while ((other = nextRequest(YES))) handle(device, other);
  }
  return 0;
}

// Exclusive creation relative to an already-opened parent: never overwrites, never follows links.
static void saveFile(LIBMTP_mtpdevice_t *device, SaveNode *node, int parent, SaveProgress *progress) {
  int fd = openat(parent, node->name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
  if (fd < 0) @throw @"destinationUnavailable";
  LIBMTP_Clear_Errorstack(device);
  BOOL writeFailed = NO;
  int copied = partialReads ? readInChunks(device, node, fd, progress, &writeFailed)
    : LIBMTP_Get_File_To_File_Descriptor(device, node->object, fd, transferProgress, progress);
  LIBMTP_Clear_Errorstack(device);
  struct stat info;
  BOOL complete = copied == 0 && fstat(fd, &info) == 0 && (uint64_t)info.st_size == node->size && fsync(fd) == 0;
  close(fd);
  if (complete) return;
  unlinkat(parent, node->name, 0);
  if (copied == 1) @throw @"cancelled";
  @throw writeFailed ? @"destinationUnavailable" : @"readUnavailable";
}
// save: storage, parent, items [{object, directory, name}], destination (an existing,
// private staging folder). One session reads the whole selection.
static NSDictionary *save(LIBMTP_mtpdevice_t *device, NSDictionary *request, NSNumber *identifier) {
  uint32_t storage = (uint32_t)field(request, @"storage", UINT32_MAX);
  uint32_t parent = (uint32_t)field(request, @"parent", UINT32_MAX);
  NSArray *selection = request[@"items"];
  NSString *destinationPath = request[@"destination"];
  if (![selection isKindOfClass:NSArray.class] || selection.count == 0 || selection.count > maximumItems ||
      ![destinationPath isKindOfClass:NSString.class] || ![destinationPath hasPrefix:@"/"]) @throw @"invalidRequest";
  SavePlan plan = {0};
  int destination = -1;
  int folders[129];
  int top = -1;
  @try {
    // Top-level files: one batched parent listing for large selections, otherwise
    // per-object metadata. Either way the storage and the kind must match.
    NSDictionary *parentItems = nil;
    LIBMTP_file_t *listed = NULL;
    if (selection.count > 16) listed = children(device, storage, parent, LIBMTP_BATCH_TYPES | LIBMTP_BATCH_SIZES, NULL);
    @try {
      if (listed) parentItems = details(listed);
      NSMutableSet *visited = [NSMutableSet set];
      for (NSDictionary *item in selection) {
        if (![item isKindOfClass:NSDictionary.class] || ![item[@"name"] isKindOfClass:NSString.class] ||
            ![item[@"directory"] isKindOfClass:NSNumber.class]) @throw @"invalidRequest";
        uint32_t object = (uint32_t)field(item, @"object", UINT32_MAX);
        BOOL directory = [item[@"directory"] boolValue];
        uint64_t size = 0;
        if (parentItems) {
          LIBMTP_file_t *match = [parentItems[@(object)] pointerValue];
          if (!match || (match->filetype == LIBMTP_FILETYPE_FOLDER) != directory) @throw @"readUnavailable";
          size = match->filesize;
        } else if (!directory) {
          LIBMTP_file_t *file = LIBMTP_Get_Filemetadata(device, object);
          LIBMTP_Clear_Errorstack(device);
          if (!file) @throw @"readUnavailable";
          BOOL valid = file->storage_id == storage && file->filetype != LIBMTP_FILETYPE_FOLDER;
          size = file->filesize;
          LIBMTP_destroy_file_t(file);
          if (!valid) @throw @"readUnavailable";
        }
        planTree(device, storage, &plan, visited, object, directory, size, [item[@"name"] UTF8String], 0, identifier);
      }
    } @finally {
      freeFiles(listed);
    }
    SaveProgress progress = {identifier, 0, 0, 0, 0, 0};
    for (size_t i = 0; i < plan.count; i++) {
      if (!plan.nodes[i].directory) { progress.total += plan.nodes[i].size; progress.totalFiles++; }
    }
    destination = open(destinationPath.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (destination < 0) @throw @"destinationUnavailable";
    emitProgress(&progress, 0);
    progress.last = now();
    for (size_t i = 0; i < plan.count; i++) {
      SaveNode *node = &plan.nodes[i];
      while (top >= (int)node->depth) close(folders[top--]);
      if (top != (int)node->depth - 1) @throw @"invalidTree";
      int parentFolder = node->depth == 0 ? destination : folders[top];
      if (isCancelled(identifier)) @throw @"cancelled";
      if (node->directory) {
        if (mkdirat(parentFolder, node->name, 0777) != 0) @throw @"destinationUnavailable";
        int folder = openat(parentFolder, node->name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        if (folder < 0) @throw @"destinationUnavailable";
        folders[++top] = folder;
        continue;
      }
      saveFile(device, node, parentFolder, &progress);
      progress.base += node->size; progress.files++;
      // Browsing continues between files (and between chunks of a large file).
      NSDictionary *other;
      while ((other = nextRequest(YES))) handle(device, other);
      if (now() - progress.last >= 0.1 || progress.files == progress.totalFiles) {
        progress.last = now();
        emitProgress(&progress, progress.base);
      }
    }
    return @{@"bytes":@(progress.base), @"files":@(progress.files)};
  } @finally {
    while (top >= 0) close(folders[top--]);
    if (destination >= 0) close(destination);
    freePlan(&plan);
  }
}

#pragma mark Session

static void handle(LIBMTP_mtpdevice_t *device, NSDictionary *request) {
  @autoreleasepool {
    NSNumber *identifier = request[@"id"];
    @try {
      if (isCancelled(identifier)) @throw @"cancelled";
      NSString *operation = request[@"op"];
      id result = nil;
      if ([operation isEqual:@"info"]) result = info(device);
      else if ([operation isEqual:@"list"]) {
        result = list(device, (uint32_t)field(request, @"storage", UINT32_MAX), (uint32_t)field(request, @"parent", UINT32_MAX));
      } else if ([operation isEqual:@"details"]) {
        result = listDetails(device, (uint32_t)field(request, @"storage", UINT32_MAX), (uint32_t)field(request, @"parent", UINT32_MAX));
      } else if ([operation isEqual:@"thumbnail"]) {
        result = thumbnail(device, (uint32_t)field(request, @"object", UINT32_MAX));
      } else if ([operation isEqual:@"save"]) {
        result = save(device, request, identifier);
      } else @throw @"invalidRequest";
      emit(@{@"id":identifier, @"result":result});
    } @catch (NSString *error) {
      emit(@{@"id":identifier, @"error":error});
    }
    forget(identifier);
  }
}
static int serve(const char *requested) {
  LIBMTP_raw_device_t *raw = NULL;
  int count = 0;
  LIBMTP_mtpdevice_t *device = NULL;
  LIBMTP_Init();
  LIBMTP_error_number_t detected = LIBMTP_Detect_Raw_Devices(&raw, &count);
  if (detected == LIBMTP_ERROR_NONE) {
    NSString *wanted = text(requested);
    for (int i = 0; i < count; i++) {
      if ([token(&raw[i]) isEqual:wanted]) { device = LIBMTP_Open_Raw_Device_Uncached(&raw[i]); break; }
    }
  }
  free(raw);
  if (!device) {
    emit(@{@"error":detected == LIBMTP_ERROR_NONE || detected == LIBMTP_ERROR_NO_DEVICE_ATTACHED ? @"deviceUnavailable" : @"usbUnavailable"});
    return 1;
  }
  condition = [NSCondition new];
  queue = [NSMutableArray array];
  cancelled = [NSMutableSet set];
  pthread_t reader;
  if (pthread_create(&reader, NULL, readRequests, NULL) != 0) {
    LIBMTP_Release_Device(device);
    emit(@{@"error":@"usbUnavailable"});
    return 1;
  }
  pthread_detach(reader);
  partialReads = LIBMTP_Check_Capability(device, LIBMTP_DEVICECAP_GetPartialObject) != 0;
  emit(@{@"ready":@YES});
  NSDictionary *request;
  while (!outputBroken && (request = nextRequest(NO))) handle(device, request);
  LIBMTP_Release_Device(device);
  return 0;
}

int main(int argc, const char **argv) {
  @autoreleasepool {
    signal(SIGPIPE, SIG_IGN);
    jsonOutput = dup(STDOUT_FILENO);
    dup2(STDERR_FILENO, STDOUT_FILENO); // libmtp diagnostics must not corrupt JSON.
    if (argc == 2 && strcmp(argv[1], "--check-format") == 0) {
      LIBMTP_file_t folder = {.item_id=1, .filename="folder", .filetype=LIBMTP_FILETYPE_FOLDER, .modificationdate=1};
      LIBMTP_file_t file = {.item_id=2, .filename="file", .filetype=LIBMTP_FILETYPE_UNKNOWN, .filesize=7};
      NSData *data = [NSJSONSerialization dataWithJSONObject:@[itemJSON(&folder, YES), itemJSON(&file, YES)] options:0 error:NULL];
      return writeAll(jsonOutput, data.bytes, data.length) ? 0 : 1;
    }
    if (argc == 3 && strcmp(argv[1], "serve") == 0) return serve(argv[2]);
    if (argc != 2 || strcmp(argv[1], "devices") != 0) {
      emit(@{@"error":@"invalidRequest"});
      return 1;
    }
    LIBMTP_raw_device_t *raw = NULL;
    int count = 0;
    LIBMTP_Init();
    LIBMTP_error_number_t detected = LIBMTP_Detect_Raw_Devices(&raw, &count);
    if (detected != LIBMTP_ERROR_NONE && detected != LIBMTP_ERROR_NO_DEVICE_ATTACHED) {
      emit(@{@"error":@"usbUnavailable"});
      return 1;
    }
    NSMutableArray *devices = [NSMutableArray array];
    for (int i = 0; i < count && i < 64; i++) {
      [devices addObject:@{@"id":token(&raw[i]), @"name":[NSString stringWithFormat:@"Android USB %d", i + 1]}];
    }
    free(raw);
    NSData *data = [NSJSONSerialization dataWithJSONObject:devices options:0 error:NULL];
    return writeAll(jsonOutput, data.bytes, data.length) ? 0 : 1;
  }
}
