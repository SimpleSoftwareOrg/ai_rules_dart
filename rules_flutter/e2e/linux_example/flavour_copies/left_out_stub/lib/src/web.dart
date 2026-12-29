import 'dart:js_interop';

/// What the web library says.
const String stubFlavor = 'web';

/// The same for JavaScript.
JSString get stubFlavorText => stubFlavor.toJS;
