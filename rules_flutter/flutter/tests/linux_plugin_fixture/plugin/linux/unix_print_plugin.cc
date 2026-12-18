#include <gtk/gtkunixprint.h>

unsigned long unix_print_probe_type() {
  return static_cast<unsigned long>(gtk_printer_get_type());
}
