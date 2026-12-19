import 'package:core/core.dart';
import 'package:flutter/material.dart';
import 'package:shared_models/shared_models.dart';

class CounterBadge extends StatelessWidget {
  const CounterBadge({super.key, required this.counter});

  final SharedCounter counter;

  @override
  Widget build(BuildContext context) {
    return Text(formatCounterLabel(counter.value));
  }
}
