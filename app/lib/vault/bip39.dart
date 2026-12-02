// BIP-39 (English) for the 24-word recovery phrase: 256-bit master key + 8-bit
// SHA-256 checksum = 264 bits = 24 words of 11 bits. The word list is the
// published one, shipped as an asset and pinned by its SHA-256.
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as c;
import 'package:flutter/services.dart' show rootBundle;

const bip39Asset = 'assets/vault/bip39_english.txt';

/// SHA-256 of the official english.txt (LF line endings, trailing newline).
const bip39ListSha256 = '2f5eed53a4727b4bf8880d8f3f199efc90e58503646d9ff8eff3a2ed3b24dbda';

enum PhraseProblem { wrongLength, unknownWord, badChecksum }

class PhraseException implements Exception {
  const PhraseException(this.problem, {this.wordIndex});
  final PhraseProblem problem;

  /// 0-based position of the unknown word (null for the other problems).
  final int? wordIndex;

  /// Plain-language message for the UI. Never contains any word of the phrase.
  String get message => switch (problem) {
    PhraseProblem.wrongLength => 'A recovery phrase has exactly 24 words.',
    PhraseProblem.unknownWord => 'Word ${(wordIndex ?? 0) + 1} is not in the word list.',
    PhraseProblem.badChecksum => 'The words do not add up. One of them is probably wrong or in the wrong place.',
  };

  @override
  String toString() => 'PhraseException(${problem.name}${wordIndex == null ? '' : ', word ${wordIndex! + 1}'})';
}

class Bip39 {
  Bip39._(this.words) : _index = {for (var i = 0; i < words.length; i++) words[i]: i};

  final List<String> words;
  final Map<String, int> _index;

  /// From the asset bundle.
  static Future<Bip39> load() async => fromText(await rootBundle.loadString(bip39Asset));

  /// From the list text; refuses anything but the official list.
  static Bip39 fromText(String text) {
    final normalised = '${text.replaceAll('\r\n', '\n').trim()}\n';
    if (c.sha256.convert(utf8.encode(normalised)).toString() != bip39ListSha256) {
      throw StateError('BIP-39 word list is not the official one');
    }
    final ws = const LineSplitter().convert(normalised.trim());
    if (ws.length != 2048) throw StateError('BIP-39 word list must have 2048 words');
    return Bip39._(List.unmodifiable(ws));
  }

  /// 32 bytes -> 24 words.
  List<String> encode(List<int> entropy) {
    if (entropy.length != 32) throw ArgumentError('entropy must be 32 bytes');
    final cs = c.sha256.convert(entropy).bytes[0];
    final bits = [...entropy, cs]; // 264 bits
    final out = <String>[];
    for (var w = 0; w < 24; w++) {
      var v = 0;
      for (var b = 0; b < 11; b++) {
        final pos = w * 11 + b;
        v = (v << 1) | ((bits[pos >> 3] >> (7 - (pos & 7))) & 1);
      }
      out.add(words[v]);
    }
    return out;
  }

  /// Splits user text into lower-case words (any whitespace).
  static List<String> split(String phrase) =>
      phrase.trim().toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();

  /// 24 words -> 32 bytes; throws [PhraseException] on a wrong length, an
  /// unknown word or a failed checksum.
  Uint8List decode(List<String> phrase) {
    if (phrase.length != 24) throw const PhraseException(PhraseProblem.wrongLength);
    final bits = Uint8List(33);
    for (var w = 0; w < 24; w++) {
      final v = _index[phrase[w].trim().toLowerCase()];
      if (v == null) throw PhraseException(PhraseProblem.unknownWord, wordIndex: w);
      for (var b = 0; b < 11; b++) {
        if ((v >> (10 - b)) & 1 == 1) {
          final pos = w * 11 + b;
          bits[pos >> 3] |= 1 << (7 - (pos & 7));
        }
      }
    }
    final entropy = Uint8List.fromList(bits.sublist(0, 32));
    final cs = c.sha256.convert(entropy).bytes[0];
    if (cs != bits[32]) throw const PhraseException(PhraseProblem.badChecksum);
    return entropy;
  }

  bool isWord(String w) => _index.containsKey(w.trim().toLowerCase());

  /// Words starting with [prefix] (for the word-by-word entry autocomplete).
  List<String> suggest(String prefix, {int limit = 8}) {
    final p = prefix.trim().toLowerCase();
    if (p.isEmpty) return const [];
    return [
      for (final w in words)
        if (w.startsWith(p)) w,
    ].take(limit).toList();
  }
}
