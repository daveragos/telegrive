/// Letters as they are typed in a hurry. A name written `Afèr Yemègneshal`
/// is looked for as `afer yemegneshal`, and the other way round.
abstract final class PlainText {
  static const Map<String, String> _letters = {
    'a': 'àáâãäåāăąǎạảấầẩẫậắằẳẵặ', 'ae': 'æ', 'c': 'çćĉċč', 'd': 'ďđð', 'e': 'èéêëēĕėęěẹẻẽếềểễệǝə',
    'f': 'ƒ', 'g': 'ĝğġģǧ', 'h': 'ĥħḥḫ', 'i': 'ìíîïĩīĭįıỉịǐ', 'j': 'ĵ', 'k': 'ķḳ', 'l': 'ĺļľŀł',
    'n': 'ñńņňŉ', 'o': 'òóôõöøōŏőǒơọỏốồổỗộớờởỡợ', 'oe': 'œ', 'r': 'ŕŗř', 's': 'śŝşšșṣ', 'ss': 'ß',
    't': 'ţťŧțṭ', 'th': 'þ', 'u': 'ùúûüũūŭůűųǔưụủứừửữự', 'w': 'ŵ', 'y': 'ýÿŷỳỵỷỹ', 'z': 'źżžẓ',
  };

  static final Map<int, String> _plainOf = {
    for (final MapEntry(:key, :value) in _letters.entries)
      for (final rune in value.runes) rune: key,
  };

  /// The plain letter for [letter], in lower case, or null when it is one.
  static String? letterFor(String letter) => _plainOf[letter.runes.first];

  /// [text] in lower case and without accents, those written as a mark
  /// after their letter too.
  static String of(String text) {
    var ascii = true;
    for (var i = 0; i < text.length; i++) {
      if (text.codeUnitAt(i) > 127) {
        ascii = false;
        break;
      }
    }
    final lower = text.toLowerCase();
    if (ascii) return lower;
    final out = StringBuffer();
    for (final rune in lower.runes) {
      if (rune >= 0x300 && rune <= 0x36F) continue;
      final plain = _plainOf[rune];
      plain == null ? out.writeCharCode(rune) : out.write(plain);
    }
    return '$out';
  }

  /// A pattern for SQLite's GLOB that finds [text] anywhere in a name, in
  /// either case and with or without its accents.
  static String glob(String text) {
    final out = StringBuffer('*');
    for (final rune in of(text).runes) {
      final letter = String.fromCharCode(rune);
      final upper = letter.toUpperCase();
      final others = _letters[letter] ?? '';
      if (upper == letter && others.isEmpty) {
        // The signs that mean something in a pattern are taken as they are.
        out.write('*?['.contains(letter) ? '[$letter]' : letter);
        continue;
      }
      out.write('[$letter$others');
      for (final each in (letter + others).runes) {
        final big = String.fromCharCode(each).toUpperCase();
        if (big.runes.length == 1 && big.runes.first != each) out.write(big);
      }
      out.write(']');
    }
    return '${out..write('*')}';
  }
}
