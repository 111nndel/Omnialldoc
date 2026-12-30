import 'dart:typed_data';

import 'document_backend.dart' show immutableDocumentBytes;

/// Undo and redo share one byte/step budget, excluding the current document.
/// A failed native restore never enters or consumes this history.
class DocumentHistory {
  DocumentHistory({this.byteBudget = maxBytes, this.stepBudget = 10}) {
    if (byteBudget < 1 || stepBudget < 1) {
      throw ArgumentError('History budget must be positive');
    }
  }
  final int byteBudget, stepBudget;
  final List<_HistoryState> _undo = [], _redo = [];
  static const maxBytes = 24 * 1024 * 1024;
  int get retainedBytes =>
      [..._undo, ..._redo].fold(0, (n, b) => n + b.bytes.length);
  int get retainedSteps => _undo.length + _redo.length;
  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;
  Uint8List? get undoTarget => _undo.isEmpty ? null : _undo.last.bytes;
  Uint8List? get redoTarget => _redo.isEmpty ? null : _redo.last.bytes;
  int? get undoPosition => _undo.isEmpty ? null : _undo.last.position;
  int? get redoPosition => _redo.isEmpty ? null : _redo.last.position;
  void clear() {
    _undo.clear();
    _redo.clear();
  }

  void push(Uint8List bytes, {int? position, String? label}) {
    _redo.clear();
    _record(_undo, bytes, position: position, label: label);
  }

  void _record(
    List<_HistoryState> target,
    Uint8List bytes, {
    int? position,
    String? label,
  }) {
    if (bytes.length > byteBudget) {
      target.clear();
      return;
    }
    target.add(_HistoryState(immutableDocumentBytes(bytes), position, label));
    final other = identical(target, _undo) ? _redo : _undo;
    while (retainedBytes > byteBudget || retainedSteps > stepBudget) {
      if (other.isNotEmpty) {
        other.removeAt(0);
      } else {
        target.removeAt(0);
      }
    }
  }

  List<String?> labels(bool undo) => (undo ? _undo : _redo).reversed
      .map((state) => state.label)
      .toList(growable: false);

  ({Uint8List bytes, int? position})? peek(bool undo, int steps) {
    final source = undo ? _undo : _redo;
    if (steps <= 0 || steps > source.length) return null;
    final target = source[source.length - steps];
    return (bytes: target.bytes, position: target.position);
  }

  Uint8List undo(Uint8List current, {int? position}) =>
      move(current, undo: true, position: position);

  Uint8List redo(Uint8List current, {int? position}) =>
      move(current, undo: false, position: position);

  // Detach the entire path first. Recording the outgoing snapshot may evict
  // distant history when the document grows. The chosen target must survive.
  Uint8List move(
    Uint8List current, {
    required bool undo,
    int steps = 1,
    int? position,
  }) {
    final source = undo ? _undo : _redo;
    final target = undo ? _redo : _undo;
    if (steps <= 0 || steps > source.length) {
      throw StateError('No such history state');
    }
    final path = source.sublist(source.length - steps);
    source.removeRange(source.length - steps, source.length);
    for (final value in path.reversed) {
      _record(target, current, position: position, label: value.label);
      current = value.bytes;
      position = value.position;
    }
    return current;
  }
}

class _HistoryState {
  const _HistoryState(this.bytes, this.position, this.label);
  final Uint8List bytes;
  final int? position;
  final String? label;
}
