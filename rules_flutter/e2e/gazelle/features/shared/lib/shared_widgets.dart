import 'package:flutter/widgets.dart';
import 'package:shared_models/shared_models.dart';

class SharedTag extends StatelessWidget {
  const SharedTag({super.key, required this.counter});

  final SharedCounter counter;

  @override
  Widget build(BuildContext context) {
    return Text('shared:${counter.value}', textDirection: TextDirection.ltr);
  }
}
