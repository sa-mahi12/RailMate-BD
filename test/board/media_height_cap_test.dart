/// P43 polish - a feed attachment may never be taller than the viewport.
///
/// Measured on the live site on 2026-12-01: a 480x856 phone clip laid out
/// 1269 px tall and a 1080x1920 clip 1265 px, each taller than the screen, so
/// one attachment pushed the rest of the thread away. The app had the same
/// shape of defect - `Image.network(width: infinity, fit: cover)` with no height
/// bound and `AspectRatio(controller.aspectRatio)` for video - so a portrait
/// photo or clip grew to full card width times its own ratio.
///
/// This is a layout test, not a device test: it seeds the image cache with a
/// 1080x1920 bitmap so `Image.network` resolves without any network, then
/// measures what the widget actually lays out.
library;

import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:railmate_bd/features/board/media/attachment_view.dart';
import 'package:railmate_bd/features/board/media/post_attachment.dart';

void main() {
  const String url =
      'https://example.test/storage/v1/object/sign/post-media/x.jpg';

  setUp(() {
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  });

  testWidgets('a tall portrait photo is capped, not stretched to full height', (
    WidgetTester tester,
  ) async {
    final ui.Image bitmap = (await tester.runAsync(
      () => createTestImage(width: 1080, height: 1920),
    ))!;
    PaintingBinding.instance.imageCache.putIfAbsent(
      const NetworkImage(url),
      () => OneFrameImageStreamCompleter(
        Future<ImageInfo>.value(ImageInfo(image: bitmap)),
      ),
    );

    await tester.binding.setSurfaceSize(const Size(360, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: BoardAttachmentView(
              attachment: const PostAttachment(
                postId: 'p',
                ownerId: 'o',
                kind: PostAttachmentKind.image,
                storagePath: 'o/p/x.jpg',
                mimeType: 'image/jpeg',
                originalFilename: 'x.jpg',
              ),
              resolveUrl: (String path) => url,
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final Size rendered = tester.getSize(find.byType(RawImage));
    expect(rendered.width, 360);
    // 360 * (1920 / 1080) would be 640; the cap must hold it at 420.
    expect(rendered.height, kBoardMediaMaxHeight);
    expect(rendered.height, lessThan(800), reason: 'must fit on screen');
  });

  testWidgets('a wide photo keeps its natural height', (
    WidgetTester tester,
  ) async {
    final ui.Image bitmap = (await tester.runAsync(
      () => createTestImage(width: 1600, height: 900),
    ))!;
    PaintingBinding.instance.imageCache.putIfAbsent(
      const NetworkImage(url),
      () => OneFrameImageStreamCompleter(
        Future<ImageInfo>.value(ImageInfo(image: bitmap)),
      ),
    );

    await tester.binding.setSurfaceSize(const Size(360, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: BoardAttachmentView(
              attachment: const PostAttachment(
                postId: 'p',
                ownerId: 'o',
                kind: PostAttachmentKind.image,
                storagePath: 'o/p/y.jpg',
                mimeType: 'image/jpeg',
                originalFilename: 'y.jpg',
              ),
              resolveUrl: (String path) => url,
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final Size rendered = tester.getSize(find.byType(RawImage));
    expect(rendered.width, 360);
    expect(rendered.height, closeTo(360 * 900 / 1600, 0.5));
    expect(rendered.height, lessThan(kBoardMediaMaxHeight));
  });
}
