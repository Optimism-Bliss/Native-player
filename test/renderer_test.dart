import 'package:flutter_test/flutter_test.dart';
import 'package:torbox_strm_player/player/hdr/renderer.dart';

void main() {
  group('resolveRenderer', () {
    test('auto prefers gpu-next when supported', () {
      expect(resolveRenderer(VideoRenderer.auto, supported: true, failedBefore: false), 'gpu-next');
    });
    test('auto falls back to the legacy renderer after a recorded failure or without support', () {
      expect(resolveRenderer(VideoRenderer.auto, supported: true, failedBefore: true), 'gpu');
      expect(resolveRenderer(VideoRenderer.auto, supported: false, failedBefore: false), 'gpu');
    });
    test('explicit choices win over history', () {
      expect(resolveRenderer(VideoRenderer.gpuNext, supported: true, failedBefore: true), 'gpu-next');
      expect(resolveRenderer(VideoRenderer.legacy, supported: true, failedBefore: false), 'gpu');
    });
    test('explicit gpu-next on an unsupported build cannot be honoured', () {
      expect(resolveRenderer(VideoRenderer.gpuNext, supported: false, failedBefore: false), 'gpu');
    });
  });

  test('RendererState: verified state is what the plan trusts', () {
    const asked = RendererState(requested: 'gpu-next');
    expect(asked.isGpuNext, true); // before verification the request is the best guess
    final fell = asked.verified('gpu', 'gpu-next failed: unsupported');
    expect(fell.isGpuNext, false);
    expect(fell.fellBack, true);
    expect(fell.toString(), contains('gpu-next failed'));
    expect(asked.verified('gpu-next', '').fellBack, false);
  });

  test('settings round trip and unknown values', () {
    expect(VideoRenderer.parse('gpuNext'), VideoRenderer.gpuNext);
    expect(VideoRenderer.parse('legacy'), VideoRenderer.legacy);
    expect(VideoRenderer.parse(null), VideoRenderer.auto);
    expect(VideoRenderer.parse('???'), VideoRenderer.auto);
  });
}
