import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/os.dart';
import '../wm/wm.dart';

/// Recursive-descent evaluator: + − × ÷ ^ % ! ( ) and sin cos tan asin acos
/// atan ln log √ abs, constants π e, implicit multiplication ("2π", "3(4)").
class CalcParser {
  CalcParser(String src, {this.degrees = true})
      : s = src.replaceAll('×', '*').replaceAll('÷', '/').replaceAll('−', '-').replaceAll(' ', '');
  final String s;
  final bool degrees;
  int i = 0;

  static double eval(String src, {bool degrees = true}) {
    final p = CalcParser(src, degrees: degrees);
    final v = p._expr();
    if (p.i != p.s.length) throw const FormatException('Unexpected input');
    return v;
  }

  bool _eat(String t) {
    if (s.startsWith(t, i)) {
      i += t.length;
      return true;
    }
    return false;
  }

  double _expr() {
    var v = _term();
    while (true) {
      if (_eat('+')) {
        v += _term();
      } else if (_eat('-')) {
        v -= _term();
      } else {
        return v;
      }
    }
  }

  double _term() {
    var v = _unary();
    while (true) {
      if (_eat('*')) {
        v *= _unary();
      } else if (_eat('/')) {
        final d = _unary();
        if (d == 0) throw const FormatException('Cannot divide by zero');
        v /= d;
      } else if (i < s.length && RegExp(r'[0-9.(πe√a-z]').hasMatch(s[i])) {
        v *= _unary(); // implicit multiplication
      } else {
        return v;
      }
    }
  }

  double _unary() {
    if (_eat('-')) return -_unary();
    if (_eat('+')) return _unary();
    return _power();
  }

  double _power() {
    final base = _postfix();
    if (_eat('^')) return math.pow(base, _unary()).toDouble();
    return base;
  }

  double _postfix() {
    var v = _atom();
    while (true) {
      if (_eat('!')) {
        if (v < 0 || v != v.roundToDouble() || v > 170) throw const FormatException('Invalid factorial');
        var f = 1.0;
        for (var k = 2; k <= v; k++) {
          f *= k;
        }
        v = f;
      } else if (_eat('%')) {
        v /= 100;
      } else {
        return v;
      }
    }
  }

  double _rad(double x) => degrees ? x * math.pi / 180 : x;
  double _deg(double x) => degrees ? x * 180 / math.pi : x;

  double _atom() {
    if (_eat('(')) {
      final v = _expr();
      _eat(')');
      return v;
    }
    if (_eat('π')) return math.pi;
    if (_eat('√')) return _sqrt(_postfix());
    const fns = ['asin', 'acos', 'atan', 'sin', 'cos', 'tan', 'ln', 'log', 'abs', 'sqrt'];
    for (final f in fns) {
      if (_eat(f)) {
        final x = _postfix();
        switch (f) {
          case 'sin':
            return _clean(math.sin(_rad(x)));
          case 'cos':
            return _clean(math.cos(_rad(x)));
          case 'tan':
            return _clean(math.tan(_rad(x)));
          case 'asin':
            return _deg(math.asin(x));
          case 'acos':
            return _deg(math.acos(x));
          case 'atan':
            return _deg(math.atan(x));
          case 'ln':
            if (x <= 0) throw const FormatException('Invalid input');
            return math.log(x);
          case 'log':
            if (x <= 0) throw const FormatException('Invalid input');
            return math.log(x) / math.ln10;
          case 'abs':
            return x.abs();
          case 'sqrt':
            return _sqrt(x);
        }
      }
    }
    if (_eat('e')) return math.e;
    final start = i;
    while (i < s.length && RegExp(r'[0-9.]').hasMatch(s[i])) {
      i++;
    }
    if (start == i) throw const FormatException('Incomplete expression');
    final v = double.tryParse(s.substring(start, i));
    if (v == null) throw const FormatException('Invalid number');
    return v;
  }

  double _sqrt(double x) {
    if (x < 0) throw const FormatException('Invalid input');
    return math.sqrt(x);
  }

  double _clean(double v) => v.abs() < 1e-12 ? 0 : v;
}

String formatNumber(double v) {
  if (v.isNaN) return 'Error';
  if (v.isInfinite) return v > 0 ? '∞' : '-∞';
  if (v == v.roundToDouble() && v.abs() < 1e15) return v.toInt().toString();
  var s = v.toStringAsPrecision(12);
  if (s.contains('e')) return s;
  if (s.contains('.')) s = s.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
  return s;
}

class CalculatorApp extends StatefulWidget {
  const CalculatorApp({super.key, required this.window});
  final WinEntry window;

  @override
  State<CalculatorApp> createState() => _CalculatorAppState();
}

class _CalculatorAppState extends State<CalculatorApp> {
  String _expr = '';
  String _result = '0';
  String? _error;
  bool _justEvaluated = false;
  double _memory = 0;
  bool _degrees = true;
  bool _showHistory = false;
  final List<(String, String)> _history = [];
  final _focus = FocusNode();

  NeneOS get os => NeneOS.I;
  bool get _sci => os.prefs.calcScientific;

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  String? _preview() {
    if (_expr.isEmpty) return null;
    try {
      return formatNumber(CalcParser.eval(_expr, degrees: _degrees));
    } catch (_) {
      return null;
    }
  }

  double _current() {
    try {
      return _expr.isEmpty ? double.tryParse(_result) ?? 0 : CalcParser.eval(_expr, degrees: _degrees);
    } catch (_) {
      return 0;
    }
  }

  void _input(String t) {
    setState(() {
      _error = null;
      const ops = ['+', '−', '×', '÷', '^', '%', '!'];
      if (_justEvaluated) {
        _expr = ops.contains(t) ? (_result == 'Error' ? '' : _result) : '';
        _justEvaluated = false;
      }
      _expr += t;
    });
  }

  void _evaluate() {
    if (_expr.isEmpty) return;
    setState(() {
      try {
        final v = CalcParser.eval(_expr, degrees: _degrees);
        _result = formatNumber(v);
        _history.insert(0, (_expr, _result));
        if (_history.length > 50) _history.removeLast();
        _justEvaluated = true;
      } on FormatException catch (e) {
        _error = e.message;
      }
    });
  }

  void _backspace() => setState(() {
        if (_justEvaluated) {
          _expr = '';
          _justEvaluated = false;
        } else if (_expr.isNotEmpty) {
          const words = ['asin(', 'acos(', 'atan(', 'sin(', 'cos(', 'tan(', 'ln(', 'log(', 'abs('];
          final w = words.where(_expr.endsWith).firstOrNull;
          _expr = _expr.substring(0, _expr.length - (w?.length ?? 1));
        }
        _error = null;
      });

  void _clear() => setState(() {
        _expr = '';
        _result = '0';
        _error = null;
        _justEvaluated = false;
      });

  void _negate() => setState(() {
        if (_justEvaluated) {
          _expr = _result.startsWith('-') ? _result.substring(1) : '-$_result';
          _justEvaluated = false;
        } else {
          _expr = _expr.startsWith('−(') && _expr.endsWith(')') ? _expr.substring(2, _expr.length - 1) : '−($_expr)';
        }
      });

  void _unaryOp(String name) => setState(() {
        final base = _justEvaluated ? _result : _expr;
        _expr = switch (name) {
          'inv' => '1÷($base)',
          'sq' => '($base)^2',
          'sqrt' => '√($base)',
          _ => base,
        };
        _justEvaluated = false;
      });

  KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) return KeyEventResult.ignored;
    final ch = e.character;
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.enter || k == LogicalKeyboardKey.numpadEnter || ch == '=') {
      _evaluate();
    } else if (k == LogicalKeyboardKey.backspace) {
      _backspace();
    } else if (k == LogicalKeyboardKey.escape || k == LogicalKeyboardKey.delete) {
      _clear();
    } else if (ch != null && RegExp(r'^[0-9.()^%!]$').hasMatch(ch)) {
      _input(ch);
    } else if (ch == '+') {
      _input('+');
    } else if (ch == '-') {
      _input('−');
    } else if (ch == '*' || ch == 'x') {
      _input('×');
    } else if (ch == '/') {
      _input('÷');
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final preview = _preview();

    Widget key(String label, VoidCallback onTap, {int kind = 0}) {
      // kind: 0 digit, 1 function, 2 operator, 3 equals
      final bg = switch (kind) {
        3 => scheme.primary,
        2 => scheme.secondaryContainer,
        1 => scheme.onSurface.withValues(alpha: 0.06),
        _ => scheme.onSurface.withValues(alpha: 0.11),
      };
      final fg = switch (kind) {
        3 => scheme.onPrimary,
        2 => scheme.onSecondaryContainer,
        _ => scheme.onSurface,
      };
      return Padding(
        padding: const EdgeInsets.all(2.5),
        child: Material(
          color: bg,
          borderRadius: BorderRadius.circular(10),
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () {
              onTap();
              _focus.requestFocus();
            },
            child: Center(
              child: Text(label, style: TextStyle(fontSize: kind == 1 ? 15 : 19, color: fg, fontWeight: kind == 3 ? FontWeight.w600 : FontWeight.w400)),
            ),
          ),
        ),
      );
    }

    final rows = <List<Widget>>[
      if (_sci) ...[
        [
          key(_degrees ? 'DEG' : 'RAD', () => setState(() => _degrees = !_degrees), kind: 1),
          key('sin', () => _input('sin('), kind: 1),
          key('cos', () => _input('cos('), kind: 1),
          key('tan', () => _input('tan('), kind: 1),
          key('π', () => _input('π'), kind: 1),
        ],
        [
          key('xʸ', () => _input('^'), kind: 1),
          key('ln', () => _input('ln('), kind: 1),
          key('log', () => _input('log('), kind: 1),
          key('n!', () => _input('!'), kind: 1),
          key('e', () => _input('e'), kind: 1),
        ],
        [
          key('(', () => _input('('), kind: 1),
          key(')', () => _input(')'), kind: 1),
          key('asin', () => _input('asin('), kind: 1),
          key('acos', () => _input('acos('), kind: 1),
          key('|x|', () => _input('abs('), kind: 1),
        ],
      ],
      [
        key('MC', () => setState(() => _memory = 0), kind: 1),
        key('MR', () => _input(formatNumber(_memory)), kind: 1),
        key('M+', () => setState(() => _memory += _current()), kind: 1),
        key('M−', () => setState(() => _memory -= _current()), kind: 1),
        if (_sci) key('MS', () => setState(() => _memory = _current()), kind: 1),
      ],
      [
        key('%', () => _input('%'), kind: 1),
        key('CE', () => setState(() => _expr = ''), kind: 1),
        key('C', _clear, kind: 1),
        key('⌫', _backspace, kind: 1),
        if (_sci) key('mod', () => _input('%'), kind: 1),
      ],
      [
        key('¹⁄ₓ', () => _unaryOp('inv'), kind: 1),
        key('x²', () => _unaryOp('sq'), kind: 1),
        key('√x', () => _unaryOp('sqrt'), kind: 1),
        key('÷', () => _input('÷'), kind: 2),
        if (_sci) key('^', () => _input('^'), kind: 2),
      ],
      for (final r in const [
        ['7', '8', '9', '×'],
        ['4', '5', '6', '−'],
        ['1', '2', '3', '+'],
      ])
        [
          for (final c in r) key(c, () => _input(c), kind: RegExp(r'\d').hasMatch(c) ? 0 : 2),
          if (_sci) key(r[3] == '×' ? '(' : (r[3] == '−' ? ')' : '!'), () => _input(r[3] == '×' ? '(' : (r[3] == '−' ? ')' : '!')), kind: 1),
        ],
      [
        key('±', _negate),
        key('0', () => _input('0')),
        key('.', () => _input('.')),
        key('=', _evaluate, kind: 3),
        if (_sci) key('π', () => _input('π'), kind: 1),
      ],
    ];

    return Focus(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: _onKey,
      child: Row(
        children: [
          Expanded(
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Column(
                children: [
                  Row(children: [
                    SegmentedButton<bool>(
                      showSelectedIcon: false,
                      segments: const [
                        ButtonSegment(value: false, label: Text('Standard')),
                        ButtonSegment(value: true, label: Text('Scientific')),
                      ],
                      selected: {_sci},
                      onSelectionChanged: (s) => os.updatePrefs((p) => p.calcScientific = s.first),
                    ),
                    const Spacer(),
                    if (_memory != 0) Chip(label: Text('M = ${formatNumber(_memory)}'), visualDensity: VisualDensity.compact),
                    IconButton(
                      tooltip: 'History',
                      isSelected: _showHistory,
                      onPressed: () => setState(() => _showHistory = !_showHistory),
                      icon: const Icon(Icons.history),
                    ),
                  ]),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.fromLTRB(12, 14, 12, 10),
                    alignment: Alignment.centerRight,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          reverse: true,
                          child: Text(
                            _justEvaluated ? '$_expr =' : (_expr.isEmpty ? ' ' : _expr),
                            style: theme.textTheme.titleMedium?.copyWith(color: scheme.onSurface.withValues(alpha: 0.6)),
                          ),
                        ),
                        const SizedBox(height: 4),
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            _error ?? (_justEvaluated ? _result : (preview ?? (_expr.isEmpty ? _result : _expr))),
                            style: theme.textTheme.displaySmall?.copyWith(
                              fontWeight: FontWeight.w500,
                              color: _error != null ? scheme.error : null,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: Column(
                      children: [
                        for (final r in rows)
                          Expanded(child: Row(children: [for (final k in r) Expanded(child: k)])),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (_showHistory)
            Container(
              width: 220,
              decoration: BoxDecoration(border: Border(left: BorderSide(color: scheme.outlineVariant))),
              child: Column(
                children: [
                  ListTile(
                    title: const Text('History'),
                    trailing: IconButton(
                      tooltip: 'Clear history',
                      onPressed: () => setState(_history.clear),
                      icon: const Icon(Icons.delete_outline),
                    ),
                  ),
                  Expanded(
                    child: _history.isEmpty
                        ? const Center(child: Text('No history yet'))
                        : ListView(
                            children: [
                              for (final (e, r) in _history)
                                ListTile(
                                  dense: true,
                                  title: Text(e, textAlign: TextAlign.right, style: TextStyle(color: scheme.onSurface.withValues(alpha: 0.6))),
                                  subtitle: Text(r, textAlign: TextAlign.right, style: theme.textTheme.titleLarge),
                                  onTap: () => setState(() {
                                    _expr = e;
                                    _result = r;
                                    _justEvaluated = false;
                                  }),
                                ),
                            ],
                          ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
