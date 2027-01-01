import 'dart:convert';
import 'dart:typed_data';

import 'package:artofficecraft_mobile/native/document_backend.dart';
import 'package:artofficecraft_mobile/native/grid_selection.dart';
import 'package:artofficecraft_mobile/native/grid_window.dart';

/// JSON snapshots isolate UI transaction/history tests from native algorithms,
/// which are covered separately by Rust and Android round trips.
class FeaturesBackend implements DocumentBackend {
  FeaturesBackend(this.initial);
  final Map<String, dynamic> initial;
  bool failEdit = false, failInspect = false;
  final requests = <Map<String, dynamic>>[];
  Map<String, dynamic>? viewed;
  Uint8List encode(Map<String, dynamic> data) => Uint8List.fromList(
    utf8.encode(
      '${data.containsKey('pages') ? '%PDF-' : ''}${jsonEncode(data)}',
    ),
  );
  Map<String, dynamic> decode(Uint8List bytes) =>
      jsonDecode(utf8.decode(bytes).replaceFirst(RegExp(r'^%PDF-'), ''))
          as Map<String, dynamic>;
  @override
  Future<Uint8List> create([String text = '']) async => encode(initial);
  @override
  Future<Map<String, dynamic>> inspect(Uint8List bytes) async {
    if (failInspect) {
      failInspect = false;
      throw StateError('Inspection failed');
    }
    return viewed = decode(bytes);
  }

  @override
  Future<Uint8List> edit(Uint8List bytes, Map<String, dynamic> request) async {
    requests.add(Map.of(request));
    if (failEdit) throw StateError('Edit failed');
    final data = decode(bytes);
    switch (request['action']) {
      case 'chart':
      case 'pivot':
      case 'sparkline':
      case 'table':
        data['inserted'] = request['action'];
        if (request['action'] == 'pivot') {
          data['sheets'].insert(0, {'name':'Report','cells':<String,dynamic>{}});
        }
      case 'track_changes':
        data['review']['tracking'] = request['enabled'];
      case 'resolve_revision':
        data['blocks'][request['block']]['revised'] = false;
      case 'merge_text':
        for (final change in request['changes']) {
          data['blocks'][change['block']]['revised'] = true;
        }
      case 'add_comment':
        data['review']={'comments':[{'id':1,'block':request['block'],'text':request['text']}]};
      case 'cite':
        data['review']={'sources':[{'title':request['title'],'tag':'Ref1','usable':true}]};
      case 'footnote':
        data['review']={'footnotes':[{'block':request['block'],'text':request['text']}]};
      case 'resolve_comment':
        data['review']['comments'][0]['resolved']=request['resolved'];
      case 'insert_toc':
        data['review']={'hasToc':true};
      case 'slide_size':
        data['width'] = 720;
        data['height'] = 540;
      case 'slide_master':
        data['slides'][request['slide']]['layout'] = request['layout'];
        data['slides'][request['slide']]['graphics'] = request['graphics'];
      case 'add_table':
      case 'edit_table':
        final objects = data['slides'][request['slide']]['shapes'] as List;
        if (request['action'] == 'add_table') {
          objects.add({'id': 87, 'name': 'Table 87', 'movable': true,
            'rect': {'x': 20, 'y': 80, 'w': 600, 'h': 120}});
        }
        final grid = request['cells'] as List;
        objects.last['table'] = {
          'cells': grid,
          'widths': List.filled(grid.first.length as int, 100),
          'heights': List.filled(grid.length, 32),
        };
      case 'insert_picture':
        data['hasPicture']=true;
        if(data.containsKey('slides')){
          data['slides'][request['slide']]['shapes'].add({
            'id':42,'movable':true,'canDelete':true,
            'rect':{'x':0,'y':0,'w':120,'h':90},
          });
        }
      case 'calc_settings':
        data['calculation']=request;
      case 'conditional':
        data['layout']={'conditional':{
          if(request['remove']!=true)
            request['range'] as String:[
              request['operator'],request['text'] ?? request['threshold'],request['color'],
              if (request.containsKey('upper')) request['upper'],
            ],
        }};
      case 'page_setup':
        data['pageSetup'] = {request['option'] as String: request['value']};
      case 'cell_note':
        data['sheets'][request['sheet']]['cells'][request['address']] = {
          'comment': request['text'], 'input':'', 'display':'',
        };
      case 'fill_form':
        for (final change in request['changes']) {
          final field = data['form']['items'].firstWhere((f)=>f['name']==change['name']);
          field['current']=change['value'];
        }
      case 'draw':
        data['pages'][request['page']]['drawing'] = request['drawing'];
      case 'split_paragraph':
      case 'join_next':
      case 'paragraph_down':
        final blocks = data['blocks'] as List;
        final at = request['block'] as int;
        final original = blocks[at]['text'] as String;
        if (request['action'] == 'split_paragraph') {
          final cut = request['start'] as int;
          blocks[at]['text'] = original.substring(0, cut);
          blocks.insert(at + 1, {'text': original.substring(cut), 'editable': true});
        } else if (request['action'] == 'join_next') {
          blocks[at]['text'] = original + (blocks.removeAt(at + 1)['text'] as String);
        } else {
          blocks.insert(at + 1, blocks.removeAt(at));
        }
        data['paragraphs'] = blocks.map((b) => b['text']).toList();
        for (var i = 0; i < blocks.length; i++) {
          blocks[i]['block'] = i;
        }
      case 'replace_all':
      case 'replace_one':
        for (final block in data['blocks'] as List) {
          if (request['action'] == 'replace_one' &&
              block['block'] != request['block']) {
            continue;
          }
          final old = block['text'] as String;
          block['text'] = request['action'] == 'replace_all'
              ? old.replaceAll(
                  request['find'] as String,
                  request['replacement'] as String,
                )
              : old.replaceRange(
                  request['start'] as int,
                  request['end'] as int,
                  request['replacement'] as String,
                );
          block['runs'] = [
            {'text': block['text']},
          ];
        }
        data['paragraphs'] = (data['blocks'] as List)
            .map((b) => b['text'])
            .toList();
      case 'sheet_protection':
        final target = data['sheets'][request['sheet']];
        target['protected'] = target['sheetProtected'] = request['protect'];
        target['passwordRequired'] = request['protect'] == true &&
            (request['password'] as String).isNotEmpty;
      case 'sheet_structure':
        if (request['value'] != null) {
          data['sheets'][request['sheet']]['cells'][request['address']] = {
            'input': request['value'], 'display': request['value'],
          };
        }
        final sheets = data['sheets'] as List;
        switch (request['operation']) {
          case 'add':
            sheets.add({
              'name': request['name'] ?? 'Sheet${sheets.length + 1}',
              'cells': <String, dynamic>{},
            });
            data['activeSheet'] = sheets.length - 1;
          case 'freeze':
            data['layout'] = {'freeze': request['mode']=='row' ? [1,0] : null};
          case 'gridlines':
            data['layout'] = {
              ...?data['layout'] as Map?,
              'showGridlines': request['on'],
            };
          case 'tab_color':
            sheets[request['sheet']]['tabColor'] = request['color'];
          default:
            throw UnsupportedError('Sheet actions use real-engine integration tests');
        }
      case 'format_range':
      case 'clear_range':
        final range = GridSelection.parse(request['range'] as String)!;
        final cells = data['sheets'][request['sheet']]['cells'] as Map;
        for (var r = range.row; r <= range.endRow; r++) {
          for (var c = range.column; c <= range.endColumn; c++) {
            final key = '${gridColumnName(c)}${r + 1}';
            final cell = Map<String, dynamic>.from(cells[key] as Map? ?? {});
            if (request['action'] == 'clear_range') {
              cell['input'] = '';
              cell['display'] = '';
            } else {
              cell['style'] = {
                ...?cell['style'] as Map?,
                ...request['style'] as Map,
              };
            }
            cells[key] = cell;
          }
        }
      case 'edit_text':
        final shapes = data['slides'][request['slide']]['shapes'] as List;
        final shape = shapes.firstWhere((s) => s['id'] == request['shape']);
        shape['text'] = request['text'];
        if (request['format'] case final Map patch) {
          shape['textStyle'] = {...?shape['textStyle'] as Map?, ...patch};
        }
      case 'slide_theme':
        data['slides'][request['slide']]['theme']=request['theme'];
      case 'object_animation':
        data['slides'][request['slide']]['entrances']=[
          if(request['effect']!='none')
            {'shape':request['shape'],'effect':request['effect'],'ms':500},
        ];
      case 'add_shape':
        final shapes = data['slides'][request['slide']]['shapes'] as List;
        shapes.add({
          'id': 42,
          'geometry': {'name': request['preset']},
          'fillRgb': '#CC6243',
          'canFill': true, 'canDuplicate': true, 'canDelete': true,
          'movable': true,
          'rect': {'x': 320, 'y': 160, 'w': 320, 'h': 220},
        });
      case 'delete_shape':
        final shapes = data['slides'][request['slide']]['shapes'] as List;
        shapes.removeWhere((s) => s['id'] == request['shape']);
      case 'slide_background':
        final slide = data['slides'][request['slide']] as Map;
        slide['backgroundRgb'] = request['color'];
        slide['customBackground'] = request['color'] != null;
      case 'duplicate_shape':
        final shapes = data['slides'][request['slide']]['shapes'] as List;
        final source = shapes.firstWhere((s) => s['id'] == request['shape']) as Map;
        shapes.add({...source, 'id': 43});
      case 'fill_shape':
        final shapes = data['slides'][request['slide']]['shapes'] as List;
        shapes.firstWhere((s) => s['id'] == request['shape'])['fillRgb'] =
            request['color'];
      case 'rotate_180':
        for (final index in request['pages'] as List? ?? [request['page']]) {
          final page = data['pages'][index] as Map;
          page['rotation'] = ((page['rotation'] as int) + 180) % 360;
        }
      case 'rotate_cw':
        final page = data['pages'][request['page']] as Map;
        page['rotation'] = ((page['rotation'] as int) + 90) % 360;
        final w = page['width'];
        page['width'] = page['height'];
        page['height'] = w;
      case 'slide_visibility':
      case 'slide_transition':
        final first = request['slide'] as int;
        final last = request['through'] as int? ?? first;
        for (int i = first; i <= last; i++) {
          final slide = data['slides'][i] as Map;
          if (request['action'] == 'slide_visibility') {
            slide['hidden'] = request['hidden'];
          } else {
            slide['transition'] = request['effect'];
            slide['durationMs'] = 300;
          }
        }
      case 'duplicate_slide':
      case 'reverse_slides':
        final slides = data['slides'] as List;
        final first = request['slide'] as int;
        final end = (request['through'] as int? ?? first) + 1;
        final group = slides.sublist(first, end);
        if (request['action'] == 'duplicate_slide') {
          slides.insertAll(end, group);
        } else {
          slides.setRange(first, end, group.reversed);
        }
      case 'move_slide':
      case 'move_to':
        final deck = request['action'] == 'move_slide';
        final pages = data[deck ? 'slides' : 'pages'] as List;
        final start = request[deck ? 'slide' : 'page'] as int;
        final end = (request['through'] as int? ?? start) + 1;
        final moving = pages.sublist(start, end);
        pages.removeRange(start, end);
        pages.insertAll(request['to'] as int, moving);
      case 'delete':
        final pages = data['pages'] as List;
        final first = request['page'] as int;
        final last = request['through'] as int? ?? first;
        final order = request['pages'] as List?;
        if (order == null) {
          pages.removeRange(first, last + 1);
        } else {
          final sorted = List<int>.from(order)..sort();
          for (final index in sorted.reversed) {
            pages.removeAt(index);
          }
        }
      default:
        if (request['value'] != null) {
          data['sheets'][request['sheet']]['cells'][request['address']] = {
            'input': request['value'],
            'display': request['value'],
          };
        }
    }
    return encode(data);
  }
}
