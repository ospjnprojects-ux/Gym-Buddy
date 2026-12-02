// Desktop benchmark of the recovery Argon2id cost: dart run tool/argon_bench.dart
// ignore_for_file: avoid_print
import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
Future<void> main() async {
  for (final m in [32768, 65536]) {
    for (final t in [2, 3]) {
      final a = DartArgon2id(parallelism: 1, memory: m, iterations: t, hashLength: 64);
      final sw = Stopwatch()..start();
      await a.deriveKey(secretKey: SecretKey('123456|apple'.codeUnits), nonce: List.filled(16, 1));
      print('m=${m ~/ 1024}MiB t=$t: ${sw.elapsedMilliseconds} ms');
    }
  }
}
