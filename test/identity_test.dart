import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:torbox_strm_player/identity.dart';
import 'package:torbox_strm_player/settings.dart';

void main() {
  test('IdentitySpec parses short identity names, compact tokens and ignores URLs/TBS1 codes', () {
    final s1 = IdentitySpec.parse('TBS01');
    expect(s1, isNotNull);
    expect(s1!.name, 'tbs01');
    expect(s1.pin, '');
    expect(s1.isCompact, isFalse);

    final s2 = IdentitySpec.parse('  node-02_test#4821 ');
    expect(s2, isNotNull);
    expect(s2!.name, 'node-02_test');
    expect(s2.pin, '4821');

    final s3 = IdentitySpec.parse('TBID1-abc_123#9999');
    expect(s3, isNotNull);
    expect(s3!.isCompact, isTrue);
    expect(s3.compactToken, 'TBID1-abc_123');
    expect(s3.pin, '9999');

    expect(IdentitySpec.parse('TBS1-ABCD-EFGH'), isNull);
    expect(IdentitySpec.parse('https://media.example.com'), isNull);
    expect(IdentitySpec.parse('media.example.com'), isNull);
    expect(IdentitySpec.parse('192.168.1.10:8080'), isNull);
    expect(IdentitySpec.parse('localhost'), isNull);
    expect(IdentitySpec.parse('ab'), isNull);
  });

  test('IdentityCrypto matches Rust shared SHA-256-CTR + HMAC-SHA256 vector', () {
    const idHex = '46fd387461b21c7c7c3b35c1697406d02020be0bc054667881db53372d2e83ee';
    expect(IdentityCrypto.lookupId('tbs01'), idHex);

    const rec = IdentityRecord(
      v: 1,
      id: idHex,
      nonce: 'AAECAwQFBgcICQoLDA0ODw',
      ct: 'yTQ81zRfDjZLx7duOm5PBA7EsNxn7GbFEl4gAdUVnkUlTUZAoZ70Te4',
      mac: '310cc2f9ca594edfbbc023ec084c4076af33544dbb6b5c690ccaec0e2b3b88f3',
    );

    final ok = IdentityCrypto.decodeRecord('TBS01', '4821', rec);
    expect(ok?.toString(), 'https://srv-a.example.com/');
    expect(IdentityCrypto.decodeRecord('TBS01', '9999', rec), isNull);
    expect(IdentityCrypto.decodeRecord('TBS02', '4821', rec), isNull);

    const compact =
        'TBID1-eyJ2IjoxLCJzIjoidGJzMDEiLCJwIjp0cnVlLCJuIjoiQUFFQ0F3UUZCZ2NJQ1FvTERBME9EdyIsImMiOiJ5VFE4MXpSZkRqWkx4N2R1T201UEJBN0VzTnhuN0diRkVsNGdBZFVWbmtVbFRVWkFvWjcwVGU0IiwibSI6IjMxMGNjMmY5Y2E1OTRlZGZiYmMwMjNlYzA4NGM0MDc2YWYzMzU0NGRiYjZiNWM2OTBjY2FlYzBlMmIzYjg4ZjMifQ';

    final missingPin = IdentityCrypto.decodeCompact(compact);
    expect(missingPin.uri, isNull);
    expect(missingPin.needsPin, isTrue);

    final decoded = IdentityCrypto.decodeCompact(compact, pin: '4821');
    expect(decoded.identity, 'TBS01');
    expect(decoded.uri?.toString(), 'https://srv-a.example.com/');
  });

  test('IdentityRegistryStore aliases and ServerStore hide raw host behind identity label', () async {
    SharedPreferences.setMockInitialValues({});
    await IdentityRegistryStore.saveAlias('tbs01', 'https://other-node.example.com:8443');
    final res = await IdentityRegistryStore.resolve(IdentitySpec.parse('TBS01')!);
    expect(res.uri?.toString(), 'https://other-node.example.com:8443/');
    expect(res.identity, 'TBS01');

    await ServerStore.save(res.uri!, viaIdentity: res.identity);
    expect(ServerStore.hidden, isTrue);
    expect(ServerStore.label(res.uri!), 'TBS01');
    expect(ServerStore.redact('fail other-node.example.com'), 'fail [máy chủ]');

    await IdentityRegistryStore.removeAlias('TBS01');
    final aliases = await IdentityRegistryStore.loadAliases();
    expect(aliases, isEmpty);
  });
}
