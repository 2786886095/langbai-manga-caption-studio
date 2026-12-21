import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'app_theme.dart';
import 'app_localization.dart';
import 'font_library.dart';
import 'mcp_bridge.dart';
import 'project_hub_screen.dart';
import 'platform_window_title.dart';

class BubbleCaptionApp extends StatefulWidget {
  const BubbleCaptionApp({super.key});

  @override
  State<BubbleCaptionApp> createState() => _BubbleCaptionAppState();
}

class _BubbleCaptionAppState extends State<BubbleCaptionApp> {
  late final ThemeData _theme = buildAppTheme();
  String? _lastWindowTitle;

  @override
  void initState() {
    super.initState();
    AppLocaleController.instance.initialize();
    McpBridgeController.instance.initialize();
    unawaited(
      FontLibrary.instance.ensureFallbackFontsLoaded().catchError((Object _) {}),
    );
    AppLocaleController.instance.addListener(_ensureLocaleFonts);
    _ensureLocaleFonts();
  }

  void _ensureLocaleFonts() {
    if (AppLocaleController.instance.languageCode == 'ko') {
      unawaited(
        FontLibrary.instance
            .ensureExtendedCjkFallbackLoaded()
            .catchError((Object _) {}),
      );
    }
  }

  @override
  void dispose() {
    AppLocaleController.instance.removeListener(_ensureLocaleFonts);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([
        AppLocaleController.instance,
        FontLibrary.instance,
      ]),
      builder: (context, _) {
        final title = tr('浪白漫画字幕工坊');
        if (_lastWindowTitle != title) {
          _lastWindowTitle = title;
          setPlatformWindowTitle(title);
        }
        return MaterialApp(
          debugShowCheckedModeBanner: false,
          title: title,
          theme: _theme,
          locale: AppLocaleController.instance.locale,
          supportedLocales: AppLocaleController.supportedLocales,
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: const ProjectHubScreen(),
        );
      },
    );
  }
}
