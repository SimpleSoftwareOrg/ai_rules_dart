import 'package:flutter/widgets.dart';

import 'logic.dart';

class CovLabel extends StatelessWidget {
  const CovLabel(this.n, {super.key});

  final int n;

  @override
  Widget build(BuildContext context) {
    final c = classify(n);
    if (c < 0) {
      return const Text('negative', textDirection: TextDirection.ltr);
    }
    return Text('value $c', textDirection: TextDirection.ltr);
  }
}
