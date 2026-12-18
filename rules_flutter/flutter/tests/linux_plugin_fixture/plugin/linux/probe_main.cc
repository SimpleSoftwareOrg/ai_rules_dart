extern const char* pulse_probe_version();
extern int epoxy_probe_gl_version();

int main() {
  volatile const char* v = pulse_probe_version();
  volatile int gl = epoxy_probe_gl_version();
  (void)v;
  (void)gl;
  return 0;
}
