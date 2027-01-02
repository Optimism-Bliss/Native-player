import 'package:flutter_test/flutter_test.dart';
import 'package:torbox_strm_player/screens/embedded_page.dart';

void main() {
  final server = Uri.parse('https://media.example/');

  test('first visit goes through /app, later ones straight to the page', () {
    expect(EmbeddedPage.address(server, known: false).toString(), 'https://media.example/app?next=%2F');
    expect(EmbeddedPage.address(server, known: true).toString(), 'https://media.example/');
    expect(EmbeddedPage.address(Uri.parse('http://10.0.0.2:8080/'), known: true).toString(), 'http://10.0.0.2:8080/');
  });

  test('a path with a query arrives unchanged either way', () {
    final next = pageOfLink('torboxstrm://show?g=tv%7CPh%C3%A0m%20Nh%C3%A2n%20%26%20Ti%C3%AAn%7C2020')!;
    final direct = EmbeddedPage.address(server, next: next, known: true);
    expect(direct.path, '/');
    expect(direct.queryParameters, {'g': 'tv|Phàm Nhân & Tiên|2020'});
    final entry = EmbeddedPage.address(server, next: next, known: false);
    expect(entry.path, '/app');
    expect(Uri.parse(entry.queryParameters['next']!).queryParameters, {'g': 'tv|Phàm Nhân & Tiên|2020'});
  });

  test('links that lead to a page', () {
    expect(pageOfLink('torboxstrm://device?c=abcd-efgh'), '/device?c=ABCD-EFGH');
    expect(pageOfLink('torboxstrm://device?c=https://x'), null);
    expect(pageOfLink('torboxstrm://pair?h=192.168.1.20&p=47800&c=123456'), null);
    expect(pageOfLink('torboxstrm://connect?c=TBS1-XXXX'), null);
  });
}
