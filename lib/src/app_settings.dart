import 'ai_bubble_policy.dart';
import 'models.dart' show TextSizeMode, TextStyleLimits;

import 'app_settings_io.dart'
    if (dart.library.js_interop) 'app_settings_web.dart' as implementation;

class AppSettings {
  const AppSettings({
    this.exportDirectory = '',
    this.askExportLocation = true,
    this.numberedExportNames = true,
    this.languageCode = 'zh_CN',
    this.defaultTextSizeMode = TextSizeMode.fit,
    this.defaultManualFontSize = 34,
    this.aiBubblePolicy = const AiBubblePolicy(),
  });

  final String exportDirectory;
  final bool askExportLocation;
  final bool numberedExportNames;
  final String languageCode;

  // Defaults apply only to new objects without an explicit script style.
  final TextSizeMode defaultTextSizeMode;
  final double defaultManualFontSize;
  final AiBubblePolicy aiBubblePolicy;

  AppSettings copyWith({
    String? exportDirectory,
    bool? askExportLocation,
    bool? numberedExportNames,
    String? languageCode,
    TextSizeMode? defaultTextSizeMode,
    double? defaultManualFontSize,
    AiBubblePolicy? aiBubblePolicy,
  }) =>
      AppSettings(
        exportDirectory: exportDirectory ?? this.exportDirectory,
        askExportLocation: askExportLocation ?? this.askExportLocation,
        numberedExportNames: numberedExportNames ?? this.numberedExportNames,
        languageCode: languageCode ?? this.languageCode,
        defaultTextSizeMode: defaultTextSizeMode ?? this.defaultTextSizeMode,
        defaultManualFontSize: defaultManualFontSize == null
            ? this.defaultManualFontSize
            : _readManualFontSize(defaultManualFontSize),
        aiBubblePolicy: aiBubblePolicy ?? this.aiBubblePolicy,
      );

  factory AppSettings.fromJson(Map<String, dynamic> json) => AppSettings(
        exportDirectory: json['exportDirectory']?.toString() ?? '',
        askExportLocation: json['askExportLocation'] != false,
        numberedExportNames: json['numberedExportNames'] != false,
        languageCode: supportedLanguageCodes.contains(json['languageCode'])
            ? json['languageCode'].toString()
            : 'zh_CN',
        defaultTextSizeMode:
            json['defaultTextSizeMode'] == TextSizeMode.fixed.name
                ? TextSizeMode.fixed
                : TextSizeMode.fit,
        defaultManualFontSize:
            _readManualFontSize(json['defaultManualFontSize']),
        aiBubblePolicy: json['aiBubblePolicy'] is Map<String, dynamic>
            ? AiBubblePolicy.fromJson(
                json['aiBubblePolicy'] as Map<String, dynamic>,
              )
            : json['aiBubblePolicy'] is Map
                ? AiBubblePolicy.fromJson(
                    Map<String, dynamic>.from(json['aiBubblePolicy'] as Map),
                  )
                : const AiBubblePolicy(),
      );

  Map<String, Object?> toJson() => {
        'exportDirectory': exportDirectory,
        'askExportLocation': askExportLocation,
        'numberedExportNames': numberedExportNames,
        'languageCode': languageCode,
        'defaultTextSizeMode': defaultTextSizeMode.name,
        'defaultManualFontSize': defaultManualFontSize,
        if (aiBubblePolicy.isCustomized)
          'aiBubblePolicy': aiBubblePolicy.toJson(),
      };
}

// Missing, malformed or unsupported old values must never turn Auto into Manual.
double _readManualFontSize(Object? value) {
  final number = value is num ? value.toDouble() : null;
  if (number == null ||
      !number.isFinite ||
      number < TextStyleLimits.minFontSize ||
      number > TextStyleLimits.maxFontSize) {
    return 34;
  }
  return number;
}

const supportedLanguageCodes = <String>{
  'zh_CN',
  'zh_TW',
  'en',
  'ja',
  'ko',
};

Future<AppSettings> loadAppSettings() => implementation.loadAppSettings();
Future<void> saveAppSettings(AppSettings settings) =>
    implementation.saveAppSettings(settings);
Future<String?> chooseExportDirectory() =>
    implementation.chooseExportDirectory();
