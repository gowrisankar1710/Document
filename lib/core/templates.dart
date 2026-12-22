/// Built-in templates. Every one is a normal, fully editable file.
library;

import 'models.dart';

class Template {
  const Template(this.name, this.kind, this.category, this.build);
  final String name;
  final FileKind kind;
  final String category;
  final Map<String, dynamic> Function() build;
}

const _p = BlockType.paragraph;
const _blue = 0xFF2F6BFF;
const _head = <String, dynamic>{'b': true, 'bg': 0xFF12A56F, 'c': 0xFFFFFFFF};

Map<String, dynamic> _doc(List<(BlockType, String)> lines, {Map<int, List<List<String>>> tables = const {}}) {
  final blocks = <DocBlock>[];
  for (var i = 0; i < lines.length; i++) {
    blocks.add(tables[i] != null ? DocBlock.table(tables[i]!) : DocBlock.text(lines[i].$2, lines[i].$1));
  }
  return DocContent(blocks: blocks).toJson();
}

SheetTab _tab(String name, List<List<String>> rows, {Map<int, double> widths = const {}, int header = 0}) {
  final t = SheetTab(name)..freezeRows = header + 1;
  for (var r = 0; r < rows.length; r++) {
    for (var c = 0; c < rows[r].length; c++) {
      if (rows[r][c].isNotEmpty) t.setRaw(r, c, rows[r][c]);
      if (r == header) t.patchStyle(r, c, _head);
    }
  }
  t.colWidths.addAll(widths);
  return t;
}

void _format(SheetTab t, String range, Map<String, dynamic> patch) {
  final g = CellRange.parse(range)!;
  for (var r = g.top; r <= g.bottom; r++) {
    for (var c = g.left; c <= g.right; c++) {
      t.patchStyle(r, c, patch);
    }
  }
}

final List<Template> templates = [
  Template('Meeting Notes', FileKind.document, 'Work', () => _doc([
        (BlockType.title, 'Meeting Notes'),
        (_p, 'Date:        Time:        Location:'),
        (BlockType.h2, 'Attendees'),
        (BlockType.bullet, 'Name, role'),
        (BlockType.h2, 'Agenda'),
        (BlockType.number, 'Review of last actions'),
        (BlockType.number, 'Main topic'),
        (BlockType.number, 'Open questions'),
        (BlockType.h2, 'Decisions'),
        (BlockType.bullet, ''),
        (BlockType.h2, 'Action items'),
        (BlockType.check, 'Task, owner, due date'),
        (BlockType.check, ''),
      ])),
  Template('Project Tracker', FileKind.spreadsheet, 'Work', () {
    final t = _tab('Tracker', [
      ['Task', 'Owner', 'Status', 'Priority', 'Start', 'Due', 'Progress', 'Days left'],
      for (var i = 0; i < 12; i++)
        [
          i == 0 ? 'Define scope' : i == 1 ? 'Design review' : i == 2 ? 'Build first version' : '',
          '',
          i == 0 ? 'Done' : i == 1 ? 'In progress' : i == 2 ? 'Not started' : '',
          i < 3 ? 'High' : '',
          '',
          '',
          i == 0 ? '100%' : i == 1 ? '40%' : i == 2 ? '0%' : '',
          '=IF(F${i + 2}="","",F${i + 2}-TODAY())',
        ],
      ['', '', '', '', '', 'Average', '=IFERROR(AVERAGE(G2:G13),0)', ''],
    ], widths: {0: 180, 2: 110});
    _format(t, 'E2:F13', {'f': 'date'});
    _format(t, 'G2:G14', {'f': 'percent'});
    _format(t, 'F14:G14', {'b': true});
    t.listRules.add(ListRule(const CellRange(1, 2, 12, 2), ['Not started', 'In progress', 'Blocked', 'Done']));
    t.listRules.add(ListRule(const CellRange(1, 3, 12, 3), ['High', 'Medium', 'Low']));
    t.condRules.add(CondRule(const CellRange(1, 2, 12, 2), 'eq', 'Done', 0xFFD7F3E5, 0xFF07734B));
    t.condRules.add(CondRule(const CellRange(1, 2, 12, 2), 'eq', 'Blocked', 0xFFFFDAD6, 0xFFB3261E));
    t.condRules.add(CondRule(const CellRange(1, 7, 12, 7), 'lt', '0', 0xFFFFDAD6, 0xFFB3261E));
    return SheetContent(tabs: [t]).toJson();
  }),
  Template('Business Proposal', FileKind.document, 'Work', () => _doc([
        (BlockType.title, 'Business Proposal'),
        (_p, 'Prepared for: Client name'),
        (_p, 'Prepared by: Your name'),
        (BlockType.divider, ''),
        (BlockType.h1, 'Summary'),
        (_p, 'State the problem, your solution and the result the client can expect.'),
        (BlockType.h1, 'Scope of work'),
        (BlockType.number, 'First deliverable'),
        (BlockType.number, 'Second deliverable'),
        (BlockType.number, 'Third deliverable'),
        (BlockType.h1, 'Timeline and cost'),
        (BlockType.table, ''),
        (BlockType.h1, 'Terms'),
        (BlockType.bullet, 'Payment terms'),
        (BlockType.bullet, 'Validity of this proposal'),
        (BlockType.h1, 'Acceptance'),
        (_p, 'Name:                    Signature:                    Date:'),
      ], tables: {
        11: [
          ['Phase', 'Duration', 'Cost'],
          ['Discovery', '', ''],
          ['Delivery', '', ''],
          ['Support', '', ''],
        ]
      })),
  Template('Marketing Deck', FileKind.presentation, 'Work', () {
    final t = DeckTheme.byId('sunrise');
    return DeckContent(themeId: t.id, slides: [
      SlideLayout.title.build(t, title: 'Go Further Together', body: 'Campaign plan'),
      SlideLayout.content.build(t, title: 'Goals', body: 'Who we want to reach\nWhat we want them to do\nHow we will measure it'),
      SlideLayout.twoColumns.build(t, title: 'Audience', body: 'Primary audience\nNeeds\nWhere they spend time', body2: 'Secondary audience\nNeeds\nWhere they spend time'),
      SlideLayout.picture.build(t, title: 'Creative direction', body: 'Describe the look, tone and main message.'),
      SlideLayout.content.build(t, title: 'Plan and budget', body: 'Channels\nTimeline\nBudget'),
      SlideLayout.section.build(t, title: 'Thank you', body: 'Questions'),
    ]).toJson();
  }),
  Template('Financial Model', FileKind.spreadsheet, 'Finance', () {
    const m = ['Year 1', 'Year 2', 'Year 3', 'Year 4', 'Year 5'];
    String col(int i) => columnName(i + 1);
    final a = _tab('Assumptions', [
      ['Assumption', 'Value'],
      ['Starting revenue', '1000000'],
      ['Revenue growth', '20%'],
      ['Cost of sales (share of revenue)', '40%'],
      ['Operating costs, year 1', '350000'],
      ['Operating cost growth', '8%'],
      ['Tax rate', '25%'],
      ['Discount rate', '12%'],
    ], widths: {0: 240, 1: 130});
    _format(a, 'B2:B2', {'f': 'currency', 'd': 0});
    _format(a, 'B5:B5', {'f': 'currency', 'd': 0});
    for (final r in ['B3', 'B4', 'B6', 'B7', 'B8']) {
      _format(a, r, {'f': 'percent'});
    }
    final t = _tab('Model', [
      ['', ...m],
      ['Revenue', for (var i = 0; i < 5; i++) i == 0 ? '=Assumptions!\$B\$2' : '=${col(i - 1)}2*(1+Assumptions!\$B\$3)'],
      ['Cost of sales', for (var i = 0; i < 5; i++) '=${col(i)}2*Assumptions!\$B\$4'],
      ['Gross profit', for (var i = 0; i < 5; i++) '=${col(i)}2-${col(i)}3'],
      ['Operating costs', for (var i = 0; i < 5; i++) i == 0 ? '=Assumptions!\$B\$5' : '=${col(i - 1)}5*(1+Assumptions!\$B\$6)'],
      ['Operating profit', for (var i = 0; i < 5; i++) '=${col(i)}4-${col(i)}5'],
      ['Tax', for (var i = 0; i < 5; i++) '=MAX(0,${col(i)}6*Assumptions!\$B\$7)'],
      ['Net profit', for (var i = 0; i < 5; i++) '=${col(i)}6-${col(i)}7'],
      ['Net margin', for (var i = 0; i < 5; i++) '=${col(i)}8/${col(i)}2'],
      [],
      ['Net present value', '=NPV(Assumptions!\$B\$8,B8:F8)'],
    ], widths: {0: 170, for (var i = 1; i < 6; i++) i: 120});
    t.freezeCols = 1;
    _format(t, 'B2:F8', {'f': 'currency', 'd': 0});
    _format(t, 'B9:F9', {'f': 'percent', 'd': 1});
    _format(t, 'B11:B11', {'f': 'currency', 'd': 0});
    for (final r in ['A4:F4', 'A6:F6', 'A8:F8', 'A11:B11']) {
      _format(t, r, {'b': true});
    }
    _format(t, 'A8:F8', {'o': 1});
    t.charts.add(SheetChart(type: ChartType.column, title: 'Revenue and cost of sales', range: const CellRange(0, 0, 2, 5), x: 20, y: 340, w: 480, h: 260));
    return SheetContent(tabs: [t, a]).toJson();
  }),
  Template('Resume', FileKind.document, 'Personal', () => _doc([
        (BlockType.title, 'Your Name'),
        (_p, 'Job title  |  City  |  Phone  |  Email'),
        (BlockType.divider, ''),
        (BlockType.h2, 'Profile'),
        (_p, 'Two lines on what you do and what you are looking for.'),
        (BlockType.h2, 'Experience'),
        (BlockType.h3, 'Role, Company'),
        (_p, 'Start date to end date'),
        (BlockType.bullet, 'Result you achieved, with a number'),
        (BlockType.bullet, 'Result you achieved, with a number'),
        (BlockType.h2, 'Skills'),
        (BlockType.bullet, 'Skill'),
        (BlockType.h2, 'Education'),
        (_p, 'Degree, institution, year'),
      ])),
  Template('Invoice', FileKind.spreadsheet, 'Finance', () {
    final t = _tab('Invoice', [
      ['INVOICE', '', '', ''],
      ['From', '', 'Invoice no.', ''],
      ['Bill to', '', 'Date', '=TODAY()'],
      [],
      ['Description', 'Quantity', 'Rate', 'Amount'],
      for (var i = 6; i < 14; i++) ['', '', '', '=IF(B$i="","",B$i*C$i)'],
      ['', '', 'Subtotal', '=SUM(D6:D13)'],
      ['', '', 'Tax rate', '18%'],
      ['', '', 'Tax', '=D14*D15'],
      ['', '', 'Total', '=D14+D16'],
    ], widths: {0: 240, 2: 110, 3: 130}, header: 4)
      ..freezeRows = 0;
    _format(t, 'A1:A1', {'b': true, 'z': 22, 'c': _blue});
    _format(t, 'D3:D3', {'f': 'date'});
    _format(t, 'C6:D14', {'f': 'currency'});
    _format(t, 'D15:D15', {'f': 'percent'});
    _format(t, 'D16:D17', {'f': 'currency'});
    _format(t, 'C17:D17', {'b': true, 'o': 1});
    t.rowHeights[0] = 40;
    return SheetContent(tabs: [t]).toJson();
  }),
  Template('Monthly Budget', FileKind.spreadsheet, 'Personal', () {
    final t = _tab('Budget', [
      ['Category', 'Planned', 'Actual', 'Difference'],
      for (final (i, n) in ['Rent', 'Groceries', 'Transport', 'Utilities', 'Health', 'Savings', 'Leisure', 'Other'].indexed)
        [n, '', '', '=B${i + 2}-C${i + 2}'],
      ['Total', '=SUM(B2:B9)', '=SUM(C2:C9)', '=B10-C10'],
    ], widths: {0: 160, 1: 120, 2: 120, 3: 120});
    _format(t, 'B2:D10', {'f': 'currency', 'd': 0});
    _format(t, 'A10:D10', {'b': true, 'o': 1});
    t.condRules.add(CondRule(const CellRange(1, 3, 9, 3), 'lt', '0', 0xFFFFDAD6, 0xFFB3261E));
    t.charts.add(SheetChart(type: ChartType.bar, title: 'Planned and actual', range: const CellRange(0, 0, 8, 2), x: 20, y: 310, w: 440, h: 280));
    return SheetContent(tabs: [t]).toJson();
  }),
  Template('Investor Pitch', FileKind.presentation, 'Finance', () {
    final t = DeckTheme.byId('midnight');
    return DeckContent(themeId: t.id, slides: [
      SlideLayout.title.build(t, title: 'Company name', body: 'What you do, in one line'),
      SlideLayout.content.build(t, title: 'Problem', body: 'Who has this problem\nHow they solve it today\nWhat it costs them'),
      SlideLayout.content.build(t, title: 'Solution', body: 'What you built\nWhy it is better\nWhy now'),
      SlideLayout.twoColumns.build(t, title: 'Market and model', body: 'Market size\nTarget segment', body2: 'How you earn\nPrice and margin'),
      SlideLayout.content.build(t, title: 'Traction', body: 'Customers\nRevenue\nGrowth'),
      SlideLayout.content.build(t, title: 'Team', body: 'Founder, background\nFounder, background'),
      SlideLayout.section.build(t, title: 'The ask', body: 'Amount and what it will fund'),
    ]).toJson();
  }),
  Template('Project Report', FileKind.document, 'Work', () => _doc([
        (BlockType.title, 'Project Report'),
        (_p, 'Period:        Author:'),
        (BlockType.h1, 'Status'),
        (_p, 'One paragraph: on track or not, and why.'),
        (BlockType.h1, 'Progress'),
        (BlockType.check, 'Completed item'),
        (BlockType.check, 'Next item'),
        (BlockType.h1, 'Risks'),
        (BlockType.table, ''),
        (BlockType.h1, 'Next steps'),
        (BlockType.number, 'Step, owner, date'),
      ], tables: {
        8: [
          ['Risk', 'Impact', 'Action'],
          ['', '', ''],
          ['', '', ''],
        ]
      })),
];

Map<String, dynamic> blankContent(FileKind kind) => switch (kind) {
      FileKind.document => DocContent().toJson(),
      FileKind.spreadsheet => SheetContent().toJson(),
      FileKind.presentation => DeckContent().toJson(),
    };
