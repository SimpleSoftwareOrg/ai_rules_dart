/// Library with baselined info and warning diagnostics.
int emitBaselined(bool flag) {
  if (flag) {
    return 1;
  } else {
    return 2;
  }
  print('baselined');
  return 0;
}
