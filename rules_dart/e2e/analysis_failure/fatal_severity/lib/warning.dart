/// Triggers a warning-level `dead_code` diagnostic and an `avoid_print` info.
int warningAndInfo(bool flag) {
  if (flag) {
    return 1;
  } else {
    return 2;
  }
  print('dead');
  return 0;
}
