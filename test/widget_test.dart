import 'package:flutter_test/flutter_test.dart';

import 'package:watermark_camera/services/update_service.dart';

void main() {
  test('版本比较：语义化逐段比较', () {
    expect(UpdateService.isNewer('1.4.0', '1.3.0'), isTrue);
    expect(UpdateService.isNewer('v1.4.0', '1.4.0+4'), isFalse);
    expect(UpdateService.isNewer('1.10.0', '1.9.9'), isTrue);
    expect(UpdateService.isNewer('2.0.0', '1.99.99'), isTrue);
    expect(UpdateService.isNewer('1.4', '1.4.0'), isFalse);
  });
}
