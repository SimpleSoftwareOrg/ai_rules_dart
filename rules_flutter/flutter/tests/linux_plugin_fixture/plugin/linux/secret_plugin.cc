#include <libsecret/secret.h>

unsigned int secret_probe_error_quark() {
  return secret_error_get_quark();
}
