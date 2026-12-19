/// Library with a warning and an info diagnostic.
int emitWarningAndInfo(bool flag) {
  if (flag) {
    return 1;
  } else {
    return 2;
  }
  print('unreachable');
  return 0;
}
