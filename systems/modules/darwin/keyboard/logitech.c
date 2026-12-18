#include <ctype.h>
#include <err.h>
#include <getopt.h>
#include <hidapi/hidapi_darwin.h>
#include <locale.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/param.h>
#include <time.h>
#include <wchar.h>

#define PREFIX "logitech-platform: "

struct os {
  const char *name;
  uint16_t bit;
};

static const struct os systems[] = {
    {"windows", 0x0100}, {"linux", 0x0400}, {"chrome", 0x0800}, {"android", 0x1000},
    {"macos", 0x2000},   {"ios", 0x4000},   {"webos", 0x8000},  {NULL, 0},
};

static hid_device *keyboard;

static void cleanup(void) {
  if (keyboard)
    hid_close(keyboard);
  hid_exit();
}

static void hid_failure(void) {
  const wchar_t *message = hid_error(keyboard);
  if (!message || !*message)
    errx(1, "unknown hidapi error");
  const char *hint = "";
  if (!keyboard && wcsstr(message, L"not permitted"))
    hint = "; grant Input Monitoring to the terminal running dotfiles setup";
  else if (!keyboard && wcsstr(message, L"exclusive access"))
    hint = "; stop Kanata before changing Logitech platform mode";
  errx(1, "%ls%s", message, hint);
}

static int priority(unsigned page) {
  switch (page) {
  case 0xff43:
    return 0; // Logitech HID++
  case 0xff0c:
    return 1; // Logitech vendor
  case 0x0001:
    return 2; // Generic desktop
  case 0x000c:
    return 3; // Consumer
  default:
    return 4;
  }
}

static void open_keyboard(int vendor, int product, const char *name, bool strict) {
  wchar_t filter[strlen(name) + 1];
  if (mbstowcs(filter, name, sizeof(filter) / sizeof(*filter)) == (size_t)-1)
    errx(1, "invalid product name");

  atexit(cleanup);
  if (hid_init() != 0)
    errx(1, "hid_init failed");
  hid_darwin_set_open_exclusive(0);
  struct hid_device_info *devices = hid_enumerate(vendor, product), *best = NULL;
  for (struct hid_device_info *d = devices; d; d = d->next) {
    if (!d->path)
      continue;
    if (*filter && (!d->product_string || wcscmp(filter, d->product_string)))
      continue;
    if (!best || priority(d->usage_page) < priority(best->usage_page))
      best = d;
  }
  if (!best || !*best->path) {
    hid_free_enumeration(devices);
    printf(PREFIX "no matching Logitech device 0x%04x is connected\n", product);
    exit(strict ? 1 : 0);
  }
  keyboard = hid_open_path(best->path);
  hid_free_enumeration(devices);
  if (!keyboard)
    hid_failure();
}

static unsigned be16(const uint8_t *bytes) { return (bytes[0] << 8) | bytes[1]; }

// A matching HID++ long report always contains 16 parameter bytes, valid
// until the next request. The low nibble of the function byte is our ID
static const uint8_t *request(uint8_t feature, uint8_t function, uint8_t a, uint8_t b) {
  static uint8_t reply[32];
  const uint8_t frame[20] = {0x11, 0xff, feature, (function << 4) | 0x0b, a, b};
  unsigned id = be16(frame + 2);
  int n;
  do {
    n = hid_read_timeout(keyboard, reply, sizeof(reply), 0);
  } while (n > 0); // Drain stale replies
  if (n < 0)
    hid_failure();
  n = hid_write(keyboard, frame, sizeof(frame));
  if (n < 0)
    hid_failure();
  if (n != sizeof(frame))
    errx(1, "Incomplete HID write: %d/%zu", n, sizeof(frame));

  uint64_t deadline = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + 4000000000ULL;
  for (;;) {
    uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    if (now >= deadline)
      errx(1, "timed out waiting for HID++ request 0x%04x", id);
    int ms = (deadline - now) / 1000000;
    n = hid_read_timeout(keyboard, reply, sizeof(reply), MAX(1, MIN(50, ms)));
    if (n < 0)
      hid_failure();
    if (n != sizeof(frame) || reply[0] != frame[0] ||
        (reply[1] != 0xff && reply[1] != 0))
      continue;
    if (reply[2] == 0xff && be16(reply + 3) == id)
      errx(1, "HID++ feature request 0x%04x failed with error 0x%02x", id, reply[5]);
    if (be16(reply + 2) == id)
      return reply + 4;
  }
}

static void set_platform(int desired, const struct os *os) {
  enum { GET_INFO = 0, GET_DESCRIPTOR = 1, SET_PLATFORM = 3 };
  uint8_t index = request(0, 0, 0x45, 0x31)[0]; // Root.GetFeature(MULTIPLATFORM)
  if (!index) {
    puts(PREFIX "MULTIPLATFORM feature is not available");
    return;
  }
  const uint8_t *info = request(index, GET_INFO, 0, 0);
  if (!(info[0] & 0x02)) {
    puts(PREFIX "keyboard reports MULTIPLATFORM as read-only");
    return;
  }
  int count = info[2], current = info[6];
  struct {
    uint8_t platform;
    uint16_t flags;
  } descriptors[UINT8_MAX];
  for (int i = 0; i < count; i++) {
    const uint8_t *d = request(index, GET_DESCRIPTOR, i, 0);
    descriptors[i].platform = d[0];
    descriptors[i].flags = be16(d + 2);
    if (desired < 0 && os && (descriptors[i].flags & os->bit))
      desired = d[0];
  }
  if (desired < 0 && !os)
    errx(1, "either --platform or --os is required");
  if (desired < 0)
    errx(1, "keyboard does not advertise an OS platform for %s", os->name);

  printf(PREFIX "current=%d desired=%d descriptors=[", current, desired);
  for (int i = 0; i < count; i++) {
    printf("%s%u:", i ? ", " : "", descriptors[i].platform);
    const char *sep = "";
    for (const struct os *s = systems; s->name; s++) {
      if (!(descriptors[i].flags & s->bit))
        continue;
      printf("%s%s", sep, s->name);
      sep = "/";
    }
    if (!*sep)
      printf("0x%x", descriptors[i].flags);
  }
  puts("]");
  if (current == desired) {
    puts(PREFIX "already configured");
    return;
  }
  request(index, SET_PLATFORM, 0xff, desired); // Current host only
  info = request(index, GET_INFO, 0, 0);
  if (info[6] != desired) {
    fprintf(stderr, PREFIX "MULTIPLATFORM write did not stick: ");
    for (int i = 0; i < 16; i++)
      fprintf(stderr, "%02x", info[i]);
    fputc('\n', stderr);
    exit(1);
  }
  puts(PREFIX "updated current host platform");
}

static const struct option options[] = {
    {"vendor-id", required_argument, NULL, 'v'},
    {"product-id", required_argument, NULL, 'p'},
    {"product-name", required_argument, NULL, 'n'},
    {"platform", required_argument, NULL, 'm'},
    {"os", required_argument, NULL, 'o'},
    {"strict", no_argument, NULL, 's'},
    {"help", no_argument, NULL, 'h'},
    {NULL, 0, NULL, 0},
};

// Limit option spelling suggestions to three edits
static int distance(const char *a, const char *b, int limit) {
  while (*a && tolower((unsigned char)*a) == *b) {
    a++;
    b++;
  }
  if (!*a || !*b)
    return (int)(strlen(a) + strlen(b));
  if (!limit)
    return 1;
  int replace = distance(a + 1, b + 1, limit - 1);
  int insert = distance(a, b + 1, limit - 1);
  int remove = distance(a + 1, b, limit - 1);
  return 1 + MIN(replace, MIN(insert, remove));
}

static void diagnostic(const char *message, const char *value) {
  fprintf(stderr, PREFIX "%s\"", message);
  for (const unsigned char *p = (const unsigned char *)value; *p; p++) {
    switch (*p) {
    case '\b':
      fputs("\\b", stderr);
      break;
    case '\f':
      fputs("\\f", stderr);
      break;
    case '\n':
      fputs("\\n", stderr);
      break;
    case '\r':
      fputs("\\r", stderr);
      break;
    case '\t':
      fputs("\\t", stderr);
      break;
    case '"':
    case '\\':
      fprintf(stderr, "\\%c", *p);
      break;
    default:
      if (*p < 32)
        fprintf(stderr, "\\u%04x", *p);
      else
        fputc(*p, stderr);
    }
  }
  fputs("\".\n", stderr);
}

static void unexpected(const char *arg) {
  if (!strncmp(arg, "--strict=", 9)) {
    diagnostic("Flag `--strict` does not accept a value, but got: ", arg + 9);
    exit(1);
  }
  diagnostic("Unexpected option or argument: ", arg);
  if (!strncmp(arg, "--", 2)) {
    int limit = MIN(3, strlen(arg) / 2), count = 0;
    const char *hints[2];
    int best = limit + 1;
    for (const struct option *o = options; o->val != 'h'; o++) {
      int d = distance(arg + 2, o->name, limit);
      if (d > limit)
        continue;
      if (d < best) {
        if (count)
          hints[1] = hints[0];
        hints[0] = o->name;
        best = d;
      } else
        hints[1] = o->name;
      count++;
    }
    if (count == 1)
      fprintf(stderr, "\nDid you mean `--%s`?\n", hints[0]);
    if (count == 2)
      fprintf(stderr, "\nDid you mean one of these?   `--%s`   `--%s`\n", hints[0],
              hints[1]);
  }
  exit(1);
}

enum { MISSING = -1, INVALID = -2, RANGE = -3 };

static int integer(const char *s, unsigned max) {
  char *end;
  unsigned long n = strtoul(s, &end, strncasecmp(s, "0x", 2) ? 10 : 16);
  if (!isdigit((unsigned char)*s) || *end)
    return INVALID;
  return n > max ? RANGE : (int)n;
}

static void validate(const char *name, int value, unsigned max) {
  if (value == INVALID)
    errx(1, "`--%s`: \"--%s\" must be an integer", name, name);
  if (value == RANGE)
    errx(1, "`--%s`: \"--%s\" must be between 0 and \"%u\"", name, name, max);
}

int main(int argc, char **argv) {
  setprogname("logitech-platform");
  setlocale(LC_CTYPE, "UTF-8");
  int vendor = 0x046d, product = MISSING, platform = MISSING;
  const char *name = "", *bad_os = NULL, *unknown = NULL;
  const struct os *os = NULL;
  bool strict = false;
  opterr = 0;
  while (optind < argc) {
    const char *arg = argv[optind];
    int index = -1;
    int c = getopt_long(argc, argv, "+:h", options, &index);
    if (c == -1)
      break;
    // getopt_long also accepts unambiguous prefixes; require exact names
    if (index >= 0 && strcspn(arg + 2, "=") != strlen(options[index].name))
      c = '?';
    if (c == 'h' && (!strcmp(arg, "-h") || !strcmp(arg, "--help"))) {
      puts("Set a Logitech keyboard's MULTIPLATFORM host mode\n"
           "Usage: dotfiles-logitech ([--vendor-id INTEGER...] --product-id INTEGER... "
           "[--product-name NAME...] [--platform INTEGER...] [--os TYPE...] "
           "[--strict...] | -h/--help)\n\n"
           "  --vendor-id INTEGER\n  --product-id INTEGER\n  --product-name NAME\n"
           "  --platform INTEGER\n  --os TYPE\n  --strict\n  -h, --help                "
           "  Show help information.\n");
      return 0;
    }
    if (unknown)
      continue;
    switch (c) {
    case 'v':
      if (vendor >= MISSING)
        vendor = integer(optarg, UINT16_MAX);
      break;
    case 'p':
      if (product >= MISSING)
        product = integer(optarg, UINT16_MAX);
      break;
    case 'n':
      name = optarg;
      break;
    case 'm':
      if (platform >= MISSING)
        platform = integer(optarg, UINT8_MAX);
      break;
    case 'o':
      for (os = systems; os->name && strcmp(os->name, optarg); os++) {
      }
      if (!os->name && !bad_os)
        bad_os = optarg;
      break;
    case 's':
      strict = true;
      break;
    case ':':
      errx(1, "`%s` requires `%s`.", arg,
           optopt == 'o'   ? "TYPE"
           : optopt == 'n' ? "NAME"
                           : "INTEGER");
    default:
      unknown = arg;
    }
  }
  if (unknown)
    unexpected(unknown);
  if (optind < argc)
    unexpected(argv[optind]);
  if (argc == 1 || (argc == 2 && !strcmp(argv[1], "--")))
    errx(1, "No matching option found.");
  validate("vendor-id", vendor, UINT16_MAX);
  if (product == MISSING)
    errx(1, "Expected at least 1 values, but got only 0.");
  validate("product-id", product, UINT16_MAX);
  validate("platform", platform, UINT8_MAX);
  if (bad_os) {
    diagnostic(
        "`--os`: Expected one of \"windows\", \"linux\", \"chrome\", \"android\", "
        "\"macos\", \"ios\", and \"webos\", but got ",
        bad_os);
    return 1;
  }
  open_keyboard(vendor, product, name, strict);
  set_platform(platform, os);
  return 0;
}
