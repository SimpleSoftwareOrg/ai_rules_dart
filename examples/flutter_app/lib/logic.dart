/// Formats the welcome banner text from the bundled asset greeting.
String formatBanner(String greeting, int count) {
  final String trimmed = greeting.trim();
  return '$trimmed ($count)';
}
