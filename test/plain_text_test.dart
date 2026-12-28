import 'package:flutter_test/flutter_test.dart';
import 'package:telegrive/core/format/plain_text.dart';

void main() {
  test('a name is known without its accents, however they are written', () {
    expect(PlainText.of('Afèr Yemègneshal'), 'afer yemegneshal');
    expect(PlainText.of('Alèmayèhu Eshèté'), 'alemayehu eshete');
    // The mark after its letter, as a Mac writes file names.
    expect(PlainText.of('Afe\u0300r'), 'afer');
    expect(PlainText.of('BEYONCÉ'), 'beyonce');
    expect(PlainText.of('Sigur Rós & Björk'), 'sigur ros & bjork');
    expect(PlainText.of('Straße'), 'strasse');
  });

  test('other scripts stay as they are', () {
    expect(PlainText.of('ትዝታ'), 'ትዝታ');
    expect(PlainText.of('Кино'), 'кино');
    expect(PlainText.of('勝'), '勝');
  });
}
