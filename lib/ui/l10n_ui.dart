/// Локализованный UI-кит: реэкспорт material_ui с переводящим Text.
///
/// Все экраны LAN Sync импортируют этот файл вместо material_ui, поэтому
/// статические русские строки в `Text(...)` автоматически переводятся на
/// английский при выборе языка English, без изменения каждого виджета.
library;

import 'package:material_ui/material_ui.dart' as m;
import 'package:material_ui/material_ui.dart'
    show BuildContext, StatelessWidget, Widget;

import '../l10n/l10n.dart';

export 'package:material_ui/material_ui.dart' hide Text;

/// Текстовый виджет, переводящий [data] в зависимости от активной локали.
class Text extends StatelessWidget {
  const Text(
    this.data, {
    super.key,
    this.style,
    this.strutStyle,
    this.textAlign,
    this.textDirection,
    this.locale,
    this.softWrap,
    this.overflow,
    this.textScaler,
    this.maxLines,
    this.semanticsLabel,
    this.semanticsIdentifier,
    this.textWidthBasis,
    this.textHeightBehavior,
    this.selectionColor,
  });

  final String data;
  final m.TextStyle? style;
  final m.StrutStyle? strutStyle;
  final m.TextAlign? textAlign;
  final m.TextDirection? textDirection;
  final m.Locale? locale;
  final bool? softWrap;
  final m.TextOverflow? overflow;
  final m.TextScaler? textScaler;
  final int? maxLines;
  final String? semanticsLabel;
  final String? semanticsIdentifier;
  final m.TextWidthBasis? textWidthBasis;
  final m.TextHeightBehavior? textHeightBehavior;
  final m.Color? selectionColor;

  @override
  Widget build(BuildContext context) {
    final languageCode =
        m.Localizations.maybeLocaleOf(context)?.languageCode ?? 'ru';
    final translated = translateRu(data, languageCode: languageCode);
    final translatedSemantics = semanticsLabel == null
        ? null
        : translateRu(semanticsLabel!, languageCode: languageCode);
    return m.Text(
      translated,
      style: style,
      strutStyle: strutStyle,
      textAlign: textAlign,
      textDirection: textDirection,
      locale: locale,
      softWrap: softWrap,
      overflow: overflow,
      textScaler: textScaler,
      maxLines: maxLines,
      semanticsLabel: translatedSemantics,
      semanticsIdentifier: semanticsIdentifier,
      textWidthBasis: textWidthBasis,
      textHeightBehavior: textHeightBehavior,
      selectionColor: selectionColor,
    );
  }
}

/// Короткий помощник для перевода строк вне виджета [Text] (подписи полей,
/// tooltip, вкладки, пункты навигации).
extension L10nContextX on BuildContext {
  String tr(String source) {
    final languageCode =
        m.Localizations.maybeLocaleOf(this)?.languageCode ?? 'ru';
    return translateRu(source, languageCode: languageCode);
  }
}
