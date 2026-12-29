// X-ray Lens: a phone front end for the chest X-ray enhancement and screening model.
//
// The models run on the Hugging Face Space below. The app uploads the chosen file, calls the
// Space's "run" endpoint through Gradio's HTTP API and shows what comes back.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

const spaceUrl = 'https://mukuldev99-xrayenhancement.hf.space';
const spacePage = 'https://huggingface.co/spaces/mukuldev99/xrayenhancement';
const projectPage = 'https://www.mukuldev.com.np/xray';

const plum = Color(0xFF5C1849);
const sun = Color(0xFFFFD15C);
const coral = Color(0xFFFF7D63);

void main() => runApp(const XrayLensApp());

class XrayLensApp extends StatelessWidget {
  const XrayLensApp({super.key});

  @override
  Widget build(BuildContext context) {
    ThemeData theme(Brightness b) => ThemeData(
          useMaterial3: true,
          colorScheme: ColorScheme.fromSeed(seedColor: plum, brightness: b),
        );
    return MaterialApp(
      title: 'X-ray Lens',
      debugShowCheckedModeBanner: false,
      theme: theme(Brightness.light),
      darkTheme: theme(Brightness.dark),
      home: const HomePage(),
    );
  }
}

// ---------------------------------------------------------------------------------- results

class Finding {
  Finding(this.name, this.score, this.threshold, this.flagged);
  final String name;
  final double score;
  final double threshold;
  final bool flagged;
}

class Analysis {
  Analysis({
    required this.original,
    required this.enhanced,
    required this.heatmap,
    required this.heatmapLabel,
    required this.summary,
    required this.findings,
  });
  final String? original;
  final String? enhanced;
  final String? heatmap;
  final String heatmapLabel;
  final String summary;
  final List<Finding> findings;
}

class AppError implements Exception {
  AppError(this.message);
  final String message;
  @override
  String toString() => message;
}

// ---------------------------------------------------------------------------------- API

class SpaceClient {
  final http.Client _http = http.Client();

  /// Waits until the Space answers. A sleeping Space takes about a minute to wake up.
  Future<void> wakeUp(void Function(String) status) async {
    final deadline = DateTime.now().add(const Duration(minutes: 4));
    var first = true;
    while (true) {
      try {
        final r = await _http
            .get(Uri.parse('$spaceUrl/gradio_api/info'))
            .timeout(const Duration(seconds: 20));
        if (r.statusCode == 200 && r.body.trimLeft().startsWith('{')) return;
      } on SocketException {
        throw AppError('No internet connection. Please check your connection and try again.');
      } catch (_) {
        // still starting: try again below
      }
      if (DateTime.now().isAfter(deadline)) {
        throw AppError('The server did not wake up. Please try again in a few minutes.');
      }
      if (first) {
        status('Waking up the server. This can take about a minute…');
        first = false;
      }
      await Future.delayed(const Duration(seconds: 5));
    }
  }

  Future<Analysis> analyse(File file, bool classifyEnhanced, void Function(String) status) async {
    await wakeUp(status);

    status('Uploading the X-ray…');
    final name = file.path.split(Platform.pathSeparator).last;
    final up = http.MultipartRequest('POST', Uri.parse('$spaceUrl/gradio_api/upload'))
      ..files.add(await http.MultipartFile.fromPath('files', file.path, filename: name));
    final upResp = await http.Response.fromStream(
        await _http.send(up).timeout(const Duration(minutes: 2)));
    if (upResp.statusCode != 200) {
      throw AppError('The upload failed (error ${upResp.statusCode}). Please try again.');
    }
    final serverPath = (jsonDecode(upResp.body) as List).first as String;

    status('Analysing…');
    final call = await _http
        .post(
          Uri.parse('$spaceUrl/gradio_api/call/run'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
            'data': [
              {
                'path': serverPath,
                'orig_name': name,
                'meta': {'_type': 'gradio.FileData'},
              },
              classifyEnhanced,
            ]
          }),
        )
        .timeout(const Duration(minutes: 1));
    if (call.statusCode != 200) {
      throw AppError('The server refused the request (error ${call.statusCode}).');
    }
    final eventId = (jsonDecode(call.body) as Map)['event_id'] as String;

    final result = await _http
        .get(Uri.parse('$spaceUrl/gradio_api/call/run/$eventId'))
        .timeout(const Duration(minutes: 3));
    return _parse(result.body);
  }

  /// The answer is a server-sent event stream: "event: complete" followed by "data: [...]".
  Analysis _parse(String stream) {
    String? event;
    for (final line in const LineSplitter().convert(stream)) {
      if (line.startsWith('event:')) {
        event = line.substring(6).trim();
      } else if (line.startsWith('data:') && event == 'complete') {
        return _fromOutputs(jsonDecode(line.substring(5).trim()) as List);
      } else if (line.startsWith('data:') && event == 'error') {
        final msg = line.substring(5).trim();
        throw AppError(msg.isEmpty || msg == 'null'
            ? 'The server could not analyse this file. Please check that it is a chest X-ray image.'
            : _plain(jsonDecode(msg).toString()));
      }
    }
    throw AppError('The server sent an incomplete answer. Please try again.');
  }

  Analysis _fromOutputs(List out) {
    String? url(dynamic v) {
      if (v is Map && v['__type__'] == 'update') v = v['value'];
      if (v is Map) return (v['url'] ?? '$spaceUrl/gradio_api/file=${v['path']}') as String?;
      return null;
    }

    final heat = out[2];
    final label = heat is Map && heat['label'] is String
        ? heat['label'] as String
        : 'Where the model looked';
    final table = out[4] as Map;
    final findings = <Finding>[
      for (final row in (table['data'] as List))
        Finding(
          row[0].toString(),
          (row[1] as num).toDouble(),
          (row[2] as num).toDouble(),
          row[3].toString() == 'Flagged',
        )
    ];
    return Analysis(
      original: url(out[0]),
      enhanced: url(out[1]),
      heatmap: url(heat),
      heatmapLabel: label,
      summary: out[3] as String,
      findings: findings,
    );
  }
}

/// Turns the Space's small Markdown summary into plain text.
String _plain(String md) => md
    .replaceAll(RegExp(r'^#+\s*', multiLine: true), '')
    .replaceAll('**', '')
    .replaceAll('⚠️', '•')
    .trim();

// ---------------------------------------------------------------------------------- UI

class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final _client = SpaceClient();
  File? _file;
  bool _useEnhanced = false;
  bool _busy = false;
  String _status = '';
  String? _error;
  Analysis? _result;

  static const _allowed = ['png', 'jpg', 'jpeg', 'dcm', 'dicom'];

  Future<void> _pick() async {
    // FileType.any, because Android has no file type for DICOM; the extension is checked here.
    final picked = await FilePicker.platform.pickFiles(type: FileType.any);
    final path = picked?.files.single.path;
    if (path == null) return;
    final ext = path.contains('.') ? path.split('.').last.toLowerCase() : '';
    if (!_allowed.contains(ext)) {
      setState(() => _error = 'Please choose a PNG, JPG or DICOM file.');
      return;
    }
    setState(() {
      _file = File(path);
      _result = null;
      _error = null;
    });
  }

  Future<void> _analyse() async {
    final f = _file;
    if (f == null) return;
    setState(() {
      _busy = true;
      _error = null;
      _result = null;
      _status = 'Connecting…';
    });
    try {
      final r = await _client.analyse(f, _useEnhanced, (s) {
        if (mounted) setState(() => _status = s);
      });
      if (mounted) setState(() => _result = r);
    } on AppError catch (e) {
      if (mounted) setState(() => _error = e.message);
    } on TimeoutException {
      if (mounted) setState(() => _error = 'The server took too long to answer. Please try again.');
    } on SocketException {
      if (mounted) setState(() => _error = 'No internet connection. Please check your connection and try again.');
    } catch (e) {
      if (mounted) setState(() => _error = 'Something went wrong: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('X-ray Lens'),
        actions: [
          IconButton(
            tooltip: 'About',
            icon: const Icon(Icons.info_outline),
            onPressed: () => Navigator.of(context)
                .push(MaterialPageRoute(builder: (_) => const AboutPage())),
          ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
          children: [
            Text('Chest X-ray enhancement and screening',
                style: Theme.of(context).textTheme.headlineSmall),
            const SizedBox(height: 6),
            const Text('Choose a chest X-ray. The app cleans it up and checks it for 14 common findings.'),
            const SizedBox(height: 12),
            const _Disclaimer(),
            const SizedBox(height: 16),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _pick,
                      icon: const Icon(Icons.upload_file),
                      label: Text(_file == null ? 'Choose an X-ray file' : 'Choose another file'),
                    ),
                    if (_file != null) ...[
                      const SizedBox(height: 8),
                      Text(_file!.path.split(Platform.pathSeparator).last,
                          textAlign: TextAlign.center,
                          style: TextStyle(color: cs.onSurfaceVariant)),
                    ],
                    const SizedBox(height: 4),
                    Text('PNG, JPG or DICOM. Use the original image file, not a phone photo of a film or screen.',
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.bodySmall),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      value: _useEnhanced,
                      onChanged: _busy ? null : (v) => setState(() => _useEnhanced = v),
                      title: const Text('Classify the enhanced image'),
                      subtitle: const Text('Off is usually better for good-quality X-rays.'),
                    ),
                    FilledButton.icon(
                      onPressed: _file == null || _busy ? null : _analyse,
                      icon: const Icon(Icons.biotech_outlined),
                      label: const Text('Analyse'),
                    ),
                  ],
                ),
              ),
            ),
            if (_busy) ...[
              const SizedBox(height: 20),
              const LinearProgressIndicator(),
              const SizedBox(height: 8),
              Text(_status, textAlign: TextAlign.center),
            ],
            if (_error != null) ...[
              const SizedBox(height: 16),
              Card(
                color: cs.errorContainer,
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(_error!, style: TextStyle(color: cs.onErrorContainer)),
                ),
              ),
            ],
            if (_result != null) ...[
              const SizedBox(height: 20),
              ResultView(result: _result!),
            ],
          ],
        ),
      ),
    );
  }
}

class _Disclaimer extends StatelessWidget {
  const _Disclaimer();
  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: sun, borderRadius: BorderRadius.circular(16)),
      child: const Text(
        'For research and learning only. This is not a medical device and must never be used to '
        'diagnose or treat anyone. Every X-ray must be read by a qualified doctor.',
        style: TextStyle(color: Color(0xFF2B0D23)),
      ),
    );
  }
}

class ResultView extends StatelessWidget {
  const ResultView({super.key, required this.result});
  final Analysis result;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final flagged = result.findings.where((f) => f.flagged).toList();
    final summary = _plain(result.summary);
    final lines = summary.split('\n');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Card(
          color: flagged.isEmpty ? cs.secondaryContainer : cs.tertiaryContainer,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(lines.first, style: t.titleMedium),
                if (lines.length > 1) ...[
                  const SizedBox(height: 6),
                  Text(lines.skip(1).join('\n').trim()),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        _ImageCard(title: 'Original, as the model sees it', url: result.original),
        _ImageCard(title: 'Enhanced by the U-Net', url: result.enhanced),
        _ImageCard(title: result.heatmapLabel, url: result.heatmap),
        const SizedBox(height: 12),
        Text('Scores for all 14 findings', style: t.titleMedium),
        const SizedBox(height: 4),
        Text('A finding is flagged when its score reaches its own threshold (the line). '
            'Compare each score with its threshold, not with 0.5.',
            style: t.bodySmall),
        const SizedBox(height: 8),
        for (final f in result.findings) _FindingRow(f),
      ],
    );
  }
}

class _ImageCard extends StatelessWidget {
  const _ImageCard({required this.title, required this.url});
  final String title;
  final String? url;

  @override
  Widget build(BuildContext context) {
    if (url == null) return const SizedBox.shrink();
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
            child: Text(title, style: Theme.of(context).textTheme.titleSmall),
          ),
          InteractiveViewer(
            maxScale: 5,
            child: Image.network(
              url!,
              fit: BoxFit.contain,
              loadingBuilder: (c, child, p) => p == null
                  ? child
                  : const SizedBox(height: 240, child: Center(child: CircularProgressIndicator())),
              errorBuilder: (c, e, s) => const SizedBox(
                  height: 120, child: Center(child: Text('The image could not be loaded.'))),
            ),
          ),
        ],
      ),
    );
  }
}

class _FindingRow extends StatelessWidget {
  const _FindingRow(this.f);
  final Finding f;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(f.name,
                    style: TextStyle(fontWeight: f.flagged ? FontWeight.w700 : FontWeight.w400)),
              ),
              Text('${f.score.toStringAsFixed(2)} / ${f.threshold.toStringAsFixed(2)}',
                  style: TextStyle(color: cs.onSurfaceVariant, fontSize: 13)),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: f.flagged ? coral : cs.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(f.flagged ? 'Flagged' : 'Not flagged',
                    style: TextStyle(
                        fontSize: 12,
                        color: f.flagged ? const Color(0xFF2B0D23) : cs.onSurfaceVariant)),
              ),
            ],
          ),
          const SizedBox(height: 4),
          LayoutBuilder(builder: (context, box) {
            final w = box.maxWidth;
            return SizedBox(
              height: 10,
              child: Stack(
                children: [
                  Container(
                      decoration: BoxDecoration(
                          color: cs.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(5))),
                  Container(
                      width: w * f.score.clamp(0.0, 1.0),
                      decoration: BoxDecoration(
                          color: f.flagged ? coral : cs.primary.withValues(alpha: 0.55),
                          borderRadius: BorderRadius.circular(5))),
                  Positioned(
                    left: (w * f.threshold.clamp(0.0, 1.0) - 1).clamp(0.0, w - 2),
                    top: 0,
                    bottom: 0,
                    child: Container(width: 2, color: cs.onSurface),
                  ),
                ],
              ),
            );
          }),
        ],
      ),
    );
  }
}

class AboutPage extends StatelessWidget {
  const AboutPage({super.key});

  Future<void> _open(String url) =>
      launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('About')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text('X-ray Lens', style: t.headlineSmall),
          const SizedBox(height: 8),
          const Text(
            'This app comes from my Master’s project at IOE, Pulchowk Campus: “CNN and Transformer '
            'Based Chest X-Ray Image Enhancement and Classification”.\n\n'
            'A U-Net cleans up noisy, blurry or badly exposed X-rays. A ResNet-50 combined with a '
            'Vision Transformer then scores 14 findings. The models were trained on the public NIH '
            'ChestX-ray14 dataset and reached an average AUC of 0.805 on its official test set.\n\n'
            'Your X-ray is sent to the project’s server on Hugging Face to be analysed, so the app '
            'needs an internet connection. The server sleeps when nobody uses it, so the first '
            'analysis can take about a minute.',
          ),
          const SizedBox(height: 16),
          const _Disclaimer(),
          const SizedBox(height: 16),
          ListTile(
            leading: const Icon(Icons.public),
            title: const Text('Project page'),
            subtitle: const Text('mukuldev.com.np/xray'),
            onTap: () => _open(projectPage),
          ),
          ListTile(
            leading: const Icon(Icons.open_in_new),
            title: const Text('Open the web version'),
            subtitle: const Text('Hugging Face Space'),
            onTap: () => _open(spacePage),
          ),
          const SizedBox(height: 8),
          Text('Made by Mukul Dev', style: t.bodySmall, textAlign: TextAlign.center),
        ],
      ),
    );
  }
}
