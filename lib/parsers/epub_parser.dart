import 'dart:convert';
import 'dart:io';
import 'package:archive/archive.dart';
import 'package:xml/xml.dart';

class EpubParser {
  Future<String> parse(String filePath) async {
    final bytes = await File(filePath).readAsBytes();
    final archive = ZipDecoder().decodeBytes(bytes);

    // Складываем все файлы из архива в карту по их путям
    final Map<String, ArchiveFile> files = {
      for (final file in archive)
        if (file.isFile) file.name: file
    };

    // 1. Находим путь к главному файлу книги (.opf) через META-INF/container.xml
    final containerFile = files['META-INF/container.xml'];
    if (containerFile == null) {
      throw Exception('Некорректный EPUB: отсутствует container.xml');
    }

    final containerXml = XmlDocument.parse(utf8.decode(containerFile.content as List<int>));
    final opfPath = containerXml
        .findAllElements('rootfile')
        .first
        .getAttribute('full-path')!;

    final opfDir = opfPath.contains('/')
        ? opfPath.substring(0, opfPath.lastIndexOf('/') + 1)
        : '';

    final opfFile = files[opfPath];
    if (opfFile == null) {
      throw Exception('Некорректный EPUB: не найден файл $opfPath');
    }

    final opfXml = XmlDocument.parse(utf8.decode(opfFile.content as List<int>));

    // 2. Собираем манифест И извлекаем все CSS-стили книги
    final Map<String, ({String href, String mediaType})> manifest = {};
    final StringBuffer bookCss = StringBuffer();

    for (final item in opfXml.findAllElements('item')) {
      final id = item.getAttribute('id');
      final href = item.getAttribute('href');
      final mediaType = item.getAttribute('media-type') ?? '';
      
      if (id != null && href != null) {
        final decodedHref = Uri.decodeFull(href);
        manifest[id] = (href: decodedHref, mediaType: mediaType);

        // Если это файл стилей — читаем его содержимое
        if (mediaType == 'text/css' || decodedHref.toLowerCase().endsWith('.css')) {
          final cssPath = _resolveRelativePath(opfDir, decodedHref);
          final cssFile = files[cssPath];
          if (cssFile != null) {
            var cssText = utf8.decode(cssFile.content as List<int>, allowMalformed: true);
            // Удаляем директивы @page, так как они могут ломать отступы в WebView
            cssText = cssText.replaceAll(RegExp(r'@page\s*\{[^}]*\}'), '');
            bookCss.writeln(cssText);
          }
        }
      }
    }

    // 3. Читаем порядок глав из <spine> и склеиваем их HTML
    final StringBuffer fullBodyHtml = StringBuffer();

    for (final itemref in opfXml.findAllElements('itemref')) {
      final idref = itemref.getAttribute('idref');
      final manifestItem = manifest[idref];
      if (manifestItem == null) continue;

      final chapterPath = '$opfDir${manifestItem.href}';
      final chapterFile = files[chapterPath];
      if (chapterFile == null) continue;

      final chapterContent = utf8.decode(chapterFile.content as List<int>, allowMalformed: true);
      final chapterXml = XmlDocument.parse(chapterContent);
      final body = chapterXml.findAllElements('body').firstOrNull;
      if (body == null) continue;

      // Подменяем локальные <img src="..."> на Base64 из архива
      final chapterDir = chapterPath.contains('/')
          ? chapterPath.substring(0, chapterPath.lastIndexOf('/') + 1)
          : '';

      for (final img in body.findAllElements('img')) {
        final src = img.getAttribute('src');
        if (src != null && !src.startsWith('data:')) {
          final resolvedPath = _resolveRelativePath(chapterDir, Uri.decodeFull(src));
          final imgFile = files[resolvedPath];
          if (imgFile != null) {
            final base64Str = base64Encode(imgFile.content as List<int>);
            final mime = _guessMimeType(resolvedPath);
            img.setAttribute('src', 'data:$mime;base64,$base64Str');
          }
        }
      }

      fullBodyHtml.writeln(body.innerXml);
    }

    return '''
      <html>
      <head>
      <meta charset="utf-8">
      <meta name="viewport" content="width=device-width, initial-scale=1.0">
      
      <style>
        body { max-width: 100%; overflow-x: hidden; 
                font-size: 18px; padding: 10px;
                overflow-wrap: anywhere; word-wrap: break-word; word-break: normal; hyphens: auto; }
        p { margin-bottom: 1em; }
        h1, h2, h3, h4 { margin-top: 1.5em; margin-bottom: 0.5em; }
        blockquote { color: gray; }
        .poem { margin-left: 20px; }
        .stanza { margin-bottom: 1em; }
        img, svg, table { max-width: 100%; height: auto; display: block; margin: 1em auto; } 
      </style>
      <style>
        ${bookCss.toString()}
      </style>
      </head>
      <body>
        ${fullBodyHtml.toString()}
      </body>
      </html>
      ''';
  }

  // Разрешаем относительные пути вроде "../Images/cover.jpg"
  String _resolveRelativePath(String baseDir, String relativePath) {
    final parts = '$baseDir$relativePath'.split('/');
    final normalized = <String>[];
    for (final part in parts) {
      if (part == '..' && normalized.isNotEmpty) {
        normalized.removeLast();
      } else if (part != '.' && part.isNotEmpty) {
        normalized.add(part);
      }
    }
    return normalized.join('/');
  }

  String _guessMimeType(String path) {
    final lower = path.toLowerCase();
    if (lower.endsWith('.png')) return 'image/png';
    if (lower.endsWith('.gif')) return 'image/gif';
    if (lower.endsWith('.svg')) return 'image/svg+xml';
    return 'image/jpeg';
  }
}