import 'dart:isolate';

import 'package:incremental_spawned/spawned.dart';

void main(List<String> args, SendPort port) => port.send(spawned(5));
