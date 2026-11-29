#include "hidapi.h"

int hid_init(void) { return 0; }
int hid_exit(void) { return 0; }
struct hid_device_info* hid_enumerate(unsigned short v, unsigned short p) { (void)v; (void)p; return NULL; }
void hid_free_enumeration(struct hid_device_info* devs) { (void)devs; }
hid_device* hid_open_path(const char* path) { (void)path; return NULL; }
void hid_close(hid_device* dev) { (void)dev; }
int hid_write(hid_device* d, const unsigned char* b, size_t n) { (void)d; (void)b; (void)n; return -1; }
int hid_read(hid_device* d, unsigned char* b, size_t n) { (void)d; (void)b; (void)n; return -1; }
int hid_read_timeout(hid_device* d, unsigned char* b, size_t n, int ms) { (void)d; (void)b; (void)n; (void)ms; return -1; }
const wchar_t* hid_error(hid_device* d) { (void)d; return L"hidapi stub: no HID backend"; }
