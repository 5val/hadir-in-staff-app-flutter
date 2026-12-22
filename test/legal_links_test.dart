import 'package:flutter_test/flutter_test.dart';
import 'package:hadirin_staff_app/services/legal_links.dart';

void main() {
  test('privacy policy link points to the public web page over https', () {
    expect(LegalLinks.privacyPolicyUri.scheme, 'https');
    expect(LegalLinks.privacyPolicyUri.path, '/privacy-policy');
  });
}
