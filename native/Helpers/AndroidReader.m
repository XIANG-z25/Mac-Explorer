// Read-only MTP bridge. Device writes and deletes are deliberately not exposed.
#import <Foundation/Foundation.h>
#include <libmtp.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#include <errno.h>
#include <string.h>

static uint32_t number(const char *value) {
  if (!value || !*value) @throw @"invalidRequest";
  for (const char *p = value; *p; p++) if (*p < '0' || *p > '9') @throw @"invalidRequest";
  errno = 0;
  unsigned long long result = strtoull(value, NULL, 10);
  if (errno || result > UINT32_MAX) @throw @"invalidRequest";
  return (uint32_t)result;
}
static NSString *text(const char *value) {
  return value ? [NSString stringWithUTF8String:value] ?: @"MTP" : @"MTP";
}
static NSString *token(LIBMTP_raw_device_t *raw) {
  return [NSString stringWithFormat:@"%u-%u-%u-%u", raw->bus_location, raw->devnum,
    raw->device_entry.vendor_id, raw->device_entry.product_id];
}
static NSDictionary *itemJSON(LIBMTP_file_t *file) {
  return @{@"id":@(file->item_id), @"name":text(file->filename),
    @"directory":file->filetype == LIBMTP_FILETYPE_FOLDER ? @YES : @NO,
    @"size":@(file->filesize)};
}
static void freeFiles(LIBMTP_file_t *file) {
  while (file) { LIBMTP_file_t *next = file->next; LIBMTP_destroy_file_t(file); file = next; }
}
// Device names must stay a single local path component.
static BOOL validName(const char *name) {
  if (!name) return NO;
  size_t length = strlen(name);
  return length > 0 && length <= 255 && strcmp(name, ".") != 0 && strcmp(name, "..") != 0 && !strchr(name, '/');
}
// Exclusive creation relative to an already-opened parent: never overwrites, never follows links.
static uint64_t saveFile(LIBMTP_mtpdevice_t *device, uint32_t object, uint64_t expected, int parent, const char *name) {
  int fd = openat(parent, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
  if (fd < 0) @throw @"destinationUnavailable";
  int copied = LIBMTP_Get_File_To_File_Descriptor(device, object, fd, NULL, NULL);
  struct stat info;
  BOOL complete = copied == 0 && fstat(fd, &info) == 0 && (uint64_t)info.st_size == expected && fsync(fd) == 0;
  close(fd);
  if (!complete) { unlinkat(parent, name, 0); @throw @"readUnavailable"; }
  return expected;
}
// One USB session for a whole selection: each file and subfolder would otherwise
// pay a process launch, device detection and session open/close.
static uint64_t saveTree(LIBMTP_mtpdevice_t *device, uint32_t storage, NSMutableSet<NSNumber *> *visited,
    uint32_t object, BOOL directory, uint64_t size, int parent, const char *name, int depth, uint64_t *files) {
  if (depth >= 128 || !validName(name)) @throw @"invalidTree";
  if ([visited containsObject:@(object)]) @throw @"invalidTree";
  [visited addObject:@(object)];
  if (visited.count > 100000) @throw @"tooManyItems";
  if (!directory) { uint64_t bytes = saveFile(device, object, size, parent, name); *files += 1; return bytes; }
  if (mkdirat(parent, name, 0777) != 0) @throw @"destinationUnavailable";
  int folder = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
  if (folder < 0) @throw @"destinationUnavailable";
  uint64_t bytes = 0;
  LIBMTP_file_t *children = NULL;
  @try {
    LIBMTP_Clear_Errorstack(device);
    children = LIBMTP_Get_Files_And_Folders(device, storage, object);
    if (LIBMTP_Get_Errorstack(device)) @throw @"readUnavailable";
    for (LIBMTP_file_t *child = children; child; child = child->next) {
      // Same storage check the single-file path applies to file metadata.
      if (child->filetype != LIBMTP_FILETYPE_FOLDER && child->storage_id != storage) @throw @"readUnavailable";
      // Same name mapping as listings (missing or non-UTF-8 names become "MTP").
      NS_VALID_UNTIL_END_OF_SCOPE NSString *childName = text(child->filename);
      bytes += saveTree(device, storage, visited, child->item_id, child->filetype == LIBMTP_FILETYPE_FOLDER,
        child->filesize, folder, childName.UTF8String, depth + 1, files);
    }
  } @finally {
    freeFiles(children);
    close(folder);
  }
  return bytes;
}
int main(int argc, const char **argv) {
  @autoreleasepool {
    int jsonOutput = dup(STDOUT_FILENO);
    dup2(STDERR_FILENO, STDOUT_FILENO); // libmtp diagnostics must not corrupt JSON.
    if (argc == 2 && strcmp(argv[1], "--check-format") == 0) {
      LIBMTP_file_t folder = {.item_id=1, .filename="folder", .filetype=LIBMTP_FILETYPE_FOLDER};
      LIBMTP_file_t file = {.item_id=2, .filename="file", .filetype=LIBMTP_FILETYPE_UNKNOWN};
      NSData *data = [NSJSONSerialization dataWithJSONObject:@[itemJSON(&folder), itemJSON(&file)] options:0 error:NULL];
      NSFileHandle *output = [[NSFileHandle alloc] initWithFileDescriptor:jsonOutput closeOnDealloc:YES];
      [output writeData:data];
      return 0;
    }
    LIBMTP_raw_device_t *raw = NULL;
    int count = 0;
    LIBMTP_mtpdevice_t *device = NULL;
    id response = nil;
    int result = 0;
    @try {
      if (argc < 2) @throw @"invalidRequest";
      NSString *operation = text(argv[1]);
      if (![operation isEqual:@"devices"] && ![operation isEqual:@"storages"] &&
          ![operation isEqual:@"list"] && ![operation isEqual:@"get"] && ![operation isEqual:@"save"]) @throw @"invalidRequest";
      LIBMTP_Init();
      LIBMTP_error_number_t detected = LIBMTP_Detect_Raw_Devices(&raw, &count);
      if (detected != LIBMTP_ERROR_NONE && detected != LIBMTP_ERROR_NO_DEVICE_ATTACHED) @throw @"usbUnavailable";
      if ([operation isEqual:@"devices"]) {
        if (argc != 2) @throw @"invalidRequest";
        NSMutableArray *devices = [NSMutableArray array];
        for (int i = 0; i < count && i < 64; i++) {
          [devices addObject:@{@"id":token(&raw[i]), @"name":[NSString stringWithFormat:@"Android USB %d", i + 1]}];
        }
        response = devices;
      } else {
        if (argc < 3) @throw @"invalidRequest";
        NSString *requested = text(argv[2]);
        for (int i = 0; i < count; i++) {
          if ([token(&raw[i]) isEqual:requested]) {
            device = LIBMTP_Open_Raw_Device_Uncached(&raw[i]); break;
          }
        }
        if (!device) @throw @"deviceUnavailable";
        LIBMTP_Clear_Errorstack(device);
        if ([operation isEqual:@"storages"]) {
          if (argc != 3) @throw @"invalidRequest";
          if (LIBMTP_Get_Storage(device, LIBMTP_STORAGE_SORTBY_NOTSORTED) != 0) @throw @"storageUnavailable";
          NSMutableArray *storages = [NSMutableArray array];
          for (LIBMTP_devicestorage_t *s = device->storage; s; s = s->next) {
            [storages addObject:@{@"id":@(s->id), @"name":text(s->StorageDescription)}];
          }
          response = storages;
        } else if ([operation isEqual:@"list"]) {
          if (argc != 5) @throw @"invalidRequest";
          uint32_t storage = number(argv[3]), parent = number(argv[4]);
          LIBMTP_file_t *files = LIBMTP_Get_Files_And_Folders(device, storage, parent);
          if (LIBMTP_Get_Errorstack(device)) { freeFiles(files); @throw @"readUnavailable"; }
          NSMutableArray *items = [NSMutableArray array];
          for (LIBMTP_file_t *file = files; file; file = file->next) {
            if (items.count >= 100000) { freeFiles(files); @throw @"tooManyItems"; }
            [items addObject:itemJSON(file)];
          }
          freeFiles(files); response = items;
        } else if ([operation isEqual:@"save"]) {
          // save <device> <storage> <object> <0|1 directory> <name> <existing destination folder>
          if (argc != 8 || (strcmp(argv[5], "0") != 0 && strcmp(argv[5], "1") != 0)) @throw @"invalidRequest";
          uint32_t storage = number(argv[3]), object = number(argv[4]);
          BOOL directory = argv[5][0] == '1';
          uint64_t size = 0;
          if (!directory) {
            LIBMTP_file_t *file = LIBMTP_Get_Filemetadata(device, object);
            if (!file) @throw @"readUnavailable";
            BOOL valid = file->storage_id == storage && file->filetype != LIBMTP_FILETYPE_FOLDER;
            size = file->filesize;
            LIBMTP_destroy_file_t(file);
            if (!valid) @throw @"readUnavailable";
          }
          int destination = open(argv[7], O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
          if (destination < 0) @throw @"destinationUnavailable";
          uint64_t files = 0, bytes = 0;
          @try {
            bytes = saveTree(device, storage, [NSMutableSet set], object, directory, size, destination, argv[6], 0, &files);
          } @finally { close(destination); }
          response = @{@"bytes":@(bytes), @"files":@(files)};
        } else {
          if (argc != 6) @throw @"invalidRequest";
          uint32_t storage = number(argv[3]), object = number(argv[4]);
          LIBMTP_file_t *file = LIBMTP_Get_Filemetadata(device, object);
          if (!file) @throw @"readUnavailable";
          BOOL valid = file->storage_id == storage && file->filetype != LIBMTP_FILETYPE_FOLDER;
          uint64_t expectedSize = file->filesize;
          LIBMTP_destroy_file_t(file);
          if (!valid) @throw @"readUnavailable";
          int fd = open(argv[5], O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
          if (fd < 0) @throw @"destinationUnavailable";
          int copied = LIBMTP_Get_File_To_File_Descriptor(device, object, fd, NULL, NULL);
          struct stat info;
          BOOL complete = copied == 0 && fstat(fd, &info) == 0 && (uint64_t)info.st_size == expectedSize && fsync(fd) == 0;
          close(fd);
          if (!complete) { unlink(argv[5]); @throw @"readUnavailable"; }
          response = @{@"bytes":@(expectedSize)};
        }
      }
    } @catch (NSString *error) {
      response = @{@"error":error}; result = 1;
    }
    if (device) LIBMTP_Release_Device(device);
    free(raw);
    NSData *data = [NSJSONSerialization dataWithJSONObject:response ?: @[] options:0 error:NULL];
    const uint8_t *bytes = data.bytes;
    NSUInteger remaining = data.length;
    while (remaining) {
      ssize_t written = write(jsonOutput, bytes, remaining);
      if (written < 0 && errno == EINTR) continue;
      if (written <= 0) { result = 1; break; }
      bytes += written; remaining -= written;
    }
    close(jsonOutput);
    return result;
  }
}
