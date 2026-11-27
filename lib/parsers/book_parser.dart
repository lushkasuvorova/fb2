import 'dart:io';
import 'fb2_parser.dart';
import 'txt_parser.dart';
import 'epub_parser.dart';

class BookParser {
  final _fb2Parser = Fb2Parser();
  final _txtParser = TxtParser();
  final _epubParser = EpubParser();

  Future<String> parseFile(String filePath) async {
    final file = File(filePath);

    if (!await file.exists()) {
      throw Exception('Файл не найден: $filePath');
    }

    // 1. Проверяем ZIP-сигнатуру ('PK' -> 0x50, 0x4B) для EPUB
    if (await _isZipArchive(file)) {
      return await _epubParser.parse(filePath);
    }

    // 2. Читаем как текстовый файл для FB2 и TXT
    final rawText = await file.readAsString();
    if (rawText.contains('\u0000')) {
      throw Exception('Файл является бинарным и не содержит читаемого текста');
    }

    final trimmed = rawText.trimLeft();
    final isFb2 = trimmed.startsWith('<?xml') || trimmed.contains('<FictionBook');

    return isFb2
        ? await _fb2Parser.parse(rawText)
        : await _txtParser.parse(rawText);
  }

  /// Читает первые 2 байта файла и проверяет ZIP-заголовок
    Future<bool> _isZipArchive(File file) async {
    final raf = await file.open();
    try {
      final header = await raf.read(2);
      // Проверяем первый [0] и второй [1] байты: 'P' (0x50) и 'K' (0x4B)
      return header.length == 2 && header[0] == 0x50 && header[1] == 0x4B;
    } finally {
      await raf.close();
    }
  }

}
