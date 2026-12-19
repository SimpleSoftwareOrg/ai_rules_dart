/// Library whose `dead_code` warning is demoted to info by local options.
int emitDemotedInfo(bool flag) {
  if (flag) {
    return 1;
  } else {
    return 2;
  }
  return 0;
}
