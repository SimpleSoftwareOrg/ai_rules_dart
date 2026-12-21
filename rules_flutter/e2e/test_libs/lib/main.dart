import 'package:flutter/material.dart';

/// Counter app exercised by the widget and headless-Chrome tests.
class CounterApp extends StatefulWidget {
  /// Creates a counter app.
  const new({super.key});

  @override
  State<CounterApp> createState() => _CounterAppState();
}

class _CounterAppState extends State<CounterApp> {
  int _count = 0;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Scaffold(
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                'Count: $_count',
                key: const ValueKey<String>('counter_text'),
                style: const TextStyle(color: Color(0xFF000000), fontSize: 24),
              ),
              ElevatedButton(
                key: const ValueKey<String>('increment_button'),
                onPressed: () => setState(() => _count++),
                child: const Text('Increment'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
