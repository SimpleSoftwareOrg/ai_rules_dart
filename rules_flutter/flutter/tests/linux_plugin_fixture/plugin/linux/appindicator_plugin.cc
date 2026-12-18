#ifdef HAVE_AYATANA
#include <libayatana-appindicator/app-indicator.h>
#else
#error "Expected HAVE_AYATANA from ayatana-appindicator3-0.1 CcInfo defines"
#endif

unsigned long appindicator_probe_type() {
  return app_indicator_get_type();
}
