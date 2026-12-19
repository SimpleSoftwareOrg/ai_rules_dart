import 'package:flutter/widgets.dart';

void main() => runApp(const CustomReleaseApp());

/// An image and a text in the app's own font, both from its asset bundle.
class CustomReleaseApp extends StatelessWidget {
  const CustomReleaseApp({super.key});

  @override
  Widget build(BuildContext context) {
    return const Directionality(
      textDirection: TextDirection.ltr,
      child: Column(
        children: <Widget>[
          Image(image: AssetImage('assets/dot.png'), width: 20, height: 20),
          Text('Built on a custom release', style: TextStyle(fontFamily: 'CustomSans')),
        ],
      ),
    );
  }
}
