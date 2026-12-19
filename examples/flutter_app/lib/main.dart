import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:greeting_plugin/greeting_plugin.dart';

import 'l10n/app_localizations.dart';
import 'logic.dart';

void main() {
  runApp(const ExampleApp());
}

/// Root widget for the example app.
class ExampleApp extends StatelessWidget {
  const ExampleApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      onGenerateTitle: (BuildContext context) =>
          AppLocalizations.of(context)!.appTitle,
      localizationsDelegates: const <LocalizationsDelegate<Object>>[
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: AppLocalizations.supportedLocales,
      home: const HomePage(),
    );
  }
}

/// Home screen demonstrating localization, assets, and plugin registration.
class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  int _count = 0;
  String _assetGreeting = '';

  @override
  void initState() {
    super.initState();
    rootBundle.loadString('assets/greeting.txt').then((String value) {
      if (mounted) {
        setState(() => _assetGreeting = value.trim());
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = AppLocalizations.of(context)!;
    return Scaffold(
      appBar: AppBar(title: Text(l10n.appTitle)),
      body: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: <Widget>[
            Text(
              l10n.counterLabel(_count),
              key: const ValueKey<String>('count'),
            ),
            Text(
              formatBanner(_assetGreeting, _count),
              key: const ValueKey<String>('banner'),
            ),
            Text(
              GreetingPlugin.greeting,
              key: const ValueKey<String>('plugin'),
            ),
          ],
        ),
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: () => setState(() => _count += 1),
        child: const Icon(Icons.add),
      ),
    );
  }
}
