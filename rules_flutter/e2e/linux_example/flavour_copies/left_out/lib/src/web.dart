import 'dart:js_interop';

import 'package:flutter/services.dart';

/// Where the app runs.
const String whereItRuns = 'the web, $appFlavor';

/// The same for JavaScript.
JSString get whereItRunsText => whereItRuns.toJS;
