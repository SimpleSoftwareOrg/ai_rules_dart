import 'package:web/web.dart';

/// Returns the tag name of the document's root element.
String documentElementTag() => document.documentElement?.tagName ?? '';
