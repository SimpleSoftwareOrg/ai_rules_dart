import 'package:ext_gen_root/ext_gen_root.dart';
import 'package:ext_gen_sub/ext_gen_sub.dart';
import 'package:flutter/material.dart';

void main() {
  runApp(
    MaterialApp(
      home: Scaffold(body: Text('${rootGreeting()} / ${readSubGenerated()}')),
    ),
  );
}
