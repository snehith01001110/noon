@testable import AtlasCore
import Foundation
import Testing

// KB4: the name the cursor is on, where the text itself defines it, and the replies.

/// The processor time `body` takes here: what else a busy Mac runs beside it doesn't count.
private func processorTime(_ body: () -> Void) -> Duration {
    let started = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
    body()
    return .nanoseconds(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - started)
}
private func editor(_ text: String) -> EditorText { EditorText(text as NSString, lines: LineStartIndex(text)) }
/// The text without its marks: "|" is the cursor, "«…»" what should be found.
private func marked(_ text: String) -> (text: EditorText, cursor: Int, wanted: NSRange?) {
    let plain = NSMutableString(string: text)
    func take(_ mark: String) -> Int? {
        let found = plain.range(of: mark)
        guard found.location != NSNotFound else { return nil }
        plain.deleteCharacters(in: found)
        return found.location
    }
    var cursor = take("¦") ?? 0
    let low = take("«"), high = take("»")
    if let low, low < cursor { cursor -= 1 }
    if let high, high < cursor { cursor -= 1 }
    return (editor(plain as String), cursor, low.flatMap { low in high.map { NSRange(location: low, length: $0 - low) } })
}

@Test func theNameUnderTheCursor() {
    func name(_ text: String, _ language: FileLanguage = .cpp) -> SourceName? { let m = marked(text); return m.text.name(at: NSRange(location: m.cursor, length: 0), language: language) }
    #expect(name("let val¦ue = 1")?.name == "value")
    #expect(name("value¦")?.name == "value" && name("¦value")?.name == "value")
    #expect(name("$sco¦pe.x")?.name == "$scope" && name("a_1¦")?.name == "a_1" && name("größ¦e")?.name == "größe")
    #expect(name("1¦2") == nil && name("a + ¦ b") == nil && name("") == nil && name("( ¦ )") == nil)
    #expect(name("foo.ba¦r")?.access == .member("foo") && name("foo?.ba¦r")?.access == .member("foo") && name("Foo::ba¦r")?.access == .member("Foo"))
    #expect(name("p->ba¦r")?.access == .member("p") && name("call().ba¦r")?.access == .member(nil) && name("= .ba¦r")?.access == .member(nil))
    #expect(name("foo\n    .ba¦r")?.access == .member("foo") && name("self.ba¦r")?.access == .own && name("this.ba¦r")?.access == .own)
    #expect(name("0..<ba¦r")?.access == .plain && name("0...ba¦r")?.access == .plain && name("a ? b : ba¦r")?.access == .plain)
    let text = editor("one two")
    #expect(text.name(at: NSRange(location: 0, length: 3), language: .swift)?.name == "one" && text.name(at: NSRange(location: 0, length: 5), language: .swift) == nil)
    // A lambda's body after `->` begins with a name of its own.
    for language in [FileLanguage.c, .cpp, .objectiveC, .cSharp, .php] { #expect(name("p->ba¦r", language)?.access == .member("p")) }
    for language in [FileLanguage.java, .kotlin] { #expect(name("bar -> ba¦r", language)?.access == .plain) }
}

@Test func aNameNearALine() {
    let text = editor("foo\nfood foo\n\nbar.foo\nfoobar")
    #expect(text.occurrence(of: "foo", near: 2) == NSRange(location: 9, length: 3))
    #expect(text.occurrence(of: "foo", near: 3) == NSRange(location: 9, length: 3))
    #expect(text.occurrence(of: "foo", near: 5) == NSRange(location: 18, length: 3))
    #expect(text.occurrence(of: "foo", near: 99) == NSRange(location: 18, length: 3))
    #expect(text.occurrence(of: "none", near: 1) == nil && text.occurrence(of: "foo", near: 5, within: 0) == nil && text.occurrence(of: "", near: 1) == nil)
}

/// The languages whose definitions the runtime reads.
private let outlined: Set<FileLanguage> = [.swift, .typeScript, .typeScriptReact, .javaScript, .javaScriptReact, .python, .go, .rust, .java, .kotlin]

/// What it would tell: these lines are functions'.
private func outline(_ language: FileLanguage, _ functions: [ClosedRange<Int>]) -> FileSymbols {
    FileSymbols(symbols: functions.map { SourceSymbol(name: "", kind: "function", line: $0.lowerBound, endLine: $0.upperBound) }, isSupported: outlined.contains(language))
}

/// Each text is one function; the cursor's name is its own variable or parameter.
@Test(arguments: [
    (FileLanguage.swift, "func go(from «start»: Int, to end: Int) {\n    print(sta¦rt)\n}"),
    (.swift, "func go(value: Int) {\n    let value = 1\n    if let «value» = other { print(val¦ue) }\n}"),
    (.swift, "func go() {\n    items.map { «item» in\n        ite¦m + 1\n    }\n}"),
    (.swift, "func go() {\n    items.sorted { [weak self] (left, «right») -> Bool in righ¦t > left }\n}"),
    (.swift, "func go() {\n    for «item» in items { print(ite¦m) }\n}"),
    (.typeScript, "function go(«start»: number, end?: number) {\n  return sta¦rt\n}"),
    (.typeScript, "function go({ start, «end» }: Range) {\n  return en¦d\n}"),
    (.javaScript, "function go() {\n  const { a, «b» } = load()\n  return ¦b\n}"),
    (.javaScript, "function go() {\n  return items.map((«item») => ite¦m.id)\n}"),
    (.javaScript, "function go() {\n  return items.map(«item» => ite¦m.id)\n}"),
    (.python, "def go(start, *, «end»=None):\n    return en¦d"),
    (.python, "def go(self):\n    «total» = 0\n    return tota¦l == 1"),
    (.python, "def go(self):\n    with open(p) as «f»:\n        return ¦f"),
    (.go, "func (s *Server) Go(«ctx» context.Context) {\n\tuse(ct¦x)\n}"),
    (.go, "func Go() {\n\t«value», err := load()\n\tuse(val¦ue)\n}"),
    (.rust, "fn go(«start»: usize) {\n    let mut end = sta¦rt;\n}"),
    (.rust, "fn go() {\n    let mut «end» = 1;\n    items.iter().map(|x| x + en¦d)\n}"),
    (.rust, "fn go() {\n    items.iter().map(|«item»| ite¦m + 1)\n}"),
    (.java, "void go(String «name», int size) {\n    print(nam¦e);\n}"),
    (.java, "void go() {\n    List<String> «names» = load();\n    return name¦s;\n}"),
    (.kotlin, "fun go(«name»: String) {\n    print(nam¦e)\n}"),
    (.c, "static int go(const char *«name», int size) {\n    return use(nam¦e);\n}"),
    (.cpp, "void go() {\n    std::vector<int> «items» = load();\n    use(item¦s);\n}"),
    (.cSharp, "void Go(string «name») {\n    Use(nam¦e);\n}"),
    (.ruby, "def go(«name»)\n  puts nam¦e\nend"),
    (.php, "function go(string «$name») {\n  echo $nam¦e;\n}"),
])
func aFunctionsOwnNames(_ language: FileLanguage, _ text: String) {
    let m = marked(text)
    let name = m.text.name(at: NSRange(location: m.cursor, length: 0), language: language)!
    let found = m.text.localDefinition(of: name, language: language, outline: outline(language, [1...m.text.lineCount]))
    #expect(found == m.wanted, "\(language): \(found.map { m.text.text.substring(with: NSRange(location: 0, length: $0.location)) } ?? "nothing")")
}

@Test func whatIsNotAFunctionsOwn() {
    func found(_ language: FileLanguage, _ text: String) -> NSRange? {
        let m = marked(text)
        return m.text.localDefinition(of: m.text.name(at: NSRange(location: m.cursor, length: 0), language: language)!, language: language, outline: outline(language, [1...m.text.lineCount]))
    }
    // A parameter's type, another's member, a call, and what comes after the cursor.
    #expect(found(.swift, "func go(value: Value) { let x = Val¦ue() }") == nil)
    #expect(found(.typeScript, "function go(v: Item) { return make<Ite¦m>(v) }") == nil)
    #expect(found(.java, "void go(Item item) { return new Ite¦m(); }") == nil)
    #expect(found(.swift, "func go(name: String) { other.nam¦e }") == nil)
    #expect(found(.swift, "func go() { helpe¦r()\n let helper = 1 }") == nil)
    #expect(found(.plainText, "let a = ¦a") == nil)
    // A type after `->`, though a parameter's type is the same.
    #expect(found(.rust, "pub fn merge(base: &Config, over: &Config) -> Con¦fig {\n    base\n}") == nil)
    #expect(found(.swift, "func newest(of rows: [Row]) -> Ro¦w? {\n    rows.first\n}") == nil)
    #expect(found(.rust, "fn go(f: impl Fn(Row) -> Ro¦w) {\n}") == nil)
    #expect(found(.python, "def go(rows: list[Row]) -> Ro¦w:\n    return rows[0]") == nil)
    #expect(found(.kotlin, "fun update(change: (Int) -> Ro¦w) {\n}") == nil)
    #expect(found(.kotlin, "fun update(change: (Row) -> Ro¦w) {\n}") == nil)
    #expect(found(.kotlin, "fun go(row: Row, ids: List<Int>) { ids.map { id -> Ro¦w(id) } }") == nil)
    // The nearest function around the cursor comes first, then the one around it.
    let nested = marked("func outer(«a»: Int, b: Int) {\n    func inner(b: Int) {\n        use(¦a, b)\n    }\n}")
    let name = nested.text.name(at: NSRange(location: nested.cursor, length: 0), language: .swift)!
    #expect(nested.text.localDefinition(of: name, language: .swift, outline: outline(.swift, [1...5, 2...4])) == nested.wanted)
}

/// Whole files: the cursor's name is found in the bodies around it, with the functions the
/// outline tells or without any.
@Test(arguments: [
    // What only uses the name isn't a definition: the call's, not the one to be found.
    (FileLanguage.java, [[1, 3]], "int go(int total) {\n    return compu¦te(total);\n}\nint compute(int n) {}"),
    (.java, [[1, 3]], "void go() {\n    throw new Prob¦lem(1);\n}"),
    (.cSharp, [], "class A {\n    void Go() {\n        await Loa¦d(1);\n    }\n}"),
    (.dart, [], "void go() {\n    return comp¦ute(1);\n}"),
    (.kotlin, [[1, 3]], "fun go(total: Int): Int {\n    return shri¦nk(total)\n}"),
    (.typeScript, [[1, 5]], "function go() {\n  useEffect(() => {\n    useEf¦fect(two)\n  })\n}"),
    // A callback at the top of a file, and a computed property.
    (.typeScript, [], "test('goes', () => {\n  const «result» = go()\n  expect(resul¦t)\n})"),
    (.typeScript, [], "app.get('/', (req, «res») => {\n  render(re¦s)\n})"),
    (.typeScript, [], "app.get('/', async (\n  req,\n  «res»: Response,\n) => {\n  render(re¦s)\n})"),
    (.swift, [], "var body: some View {\n    if let «preview» = model.preview {\n        Row(previ¦ew)\n    }\n    Text(preview)\n}"),
    // Not one in braces that are over: another callback's, another branch's.
    (.typeScript, [], "test('a', () => {\n  const result = 1\n})\ntest('b', () => {\n  use(resul¦t)\n})"),
    (.swift, [[1, 6]], "func go() {\n    if a {\n        let item = 1\n    }\n    use(ite¦m)\n}"),
    (.swift, [[1, 5]], "func go() {\n    print(\"}\") // }\n    let «item» = 1; print(\"\\(a) }\")\n    use(ite¦m)\n}"),
    // Attributes, comments and a type on lines of their own before the function.
    (.swift, [[1, 4]], "@MainActor\nfunc add(«entry»: Int) {\n    use(ent¦ry)\n}"),
    (.swift, [[1, 6]], "@available(\n    macOS 14, *)\n// (entry: Int)\nfunc add(«entry»: Int) {\n    use(ent¦ry)\n}"),
    (.java, [[1, 4]], "@Override\npublic void open(int «start») {\n    use(sta¦rt);\n}"),
    (.rust, [[1, 4]], "#[inline]\nfn open(«start»: usize) {\n    use_it(sta¦rt);\n}"),
    (.python, [[1, 3]], "@cache\ndef go(«user»):\n    return use¦r"),
    // An argument's name isn't a variable; a parameter on a line of its own is one.
    (.python, [[1, 5]], "def save(«user»):\n    call(\n        user=user,\n    )\n    us¦er.commit()"),
    (.python, [[1, 5]], "def save(\n    a,\n    «user»=None,\n):\n    us¦er.commit()"),
    // Without a grammar: the function around the cursor, wherever it is in the file.
    (.c, [], "int first(int size) {\n    return size;\n}\n\nstatic int\nsecond(const char *name, int «size»)\n{\n    if (size > 1) {\n        use(si¦ze);\n    }\n}"),
    (.c, [], "int first(int size) {\n    return size;\n}\nint second(void) {\n    use(si¦ze);\n}"),
    (.cSharp, [], "class A {\n    int First(int size) { return size; }\n    void Second(string «name», int size) {\n        foreach (var x in name) { Use(nam¦e); }\n    }\n}"),
    (.cSharp, [], "class A {\n    void Go(List<int> items) {\n        foreach (int «item» in items) { Use(ite¦m); }\n    }\n}"),
    (.cpp, [], "void go() {\n    for (const auto &«item» : items) { use(ite¦m); }\n}"),
    (.php, [], "<?php\nclass A {\n  function a($x) {}\n  function b($«y», int $z) {\n    foreach ($y as $k => $v) { echo $¦y; }\n  }\n}"),
    (.ruby, [], "def first(name)\nend\n\ndef second(«name»)\n  puts nam¦e\nend"),
    (.lua, [], "function a(name)\nend\nfunction b(«name»)\n  print(nam¦e)\nend"),
    (.go, [[1, 3]], "func (s *Server) Go(ctx context.Context, «id» string) (int, error) {\n\tuse(i¦d)\n}"),
    // An argument in a constant's or property's value isn't a parameter: not found here.
    (.typeScript, [], "import { routes } from './routes'\nexport const router = createRouter(rou¦tes)"),
    (.typeScript, [], "export const store = configureStore({ redu¦cer, log })"),
    (.typeScriptReact, [], "function «Row»() { return null }\nexport const Fast = memo(Ro¦w)"),
    (.python, [], "from a import settings\napp = App(sett¦ings)"),
    (.swift, [], "final class Model {\n    let queue = Queue(lim¦it)\n}"),
    (.swift, [], "final class Model {\n    lazy var one = make(lim¦it, 2)\n}"),
    (.go, [], "package a\nvar server = New(con¦fig)"),
    (.rust, [], "static QUEUE: Queue = Queue::new(LIM¦IT);"),
    // In a type's body, nothing from what is over above it.
    (.typeScript, [], "interface Props {\n  onSelect: (item: Item) => void\n  items: It¦em[]\n}"),
    (.typeScript, [], "type Props = {\n  onSelect: (item: It¦em) => void\n}"),
    (.typeScript, [], "type Props = {\n  onSelect: (item: Item) => void\n  item: ite¦m\n}"),
    (.python, [], "from config import settings\ndef load():\n    settings = read()\nclass Model:\n    title = Field(sett¦ings)"),
    (.python, [[4, 5]], "class Model:\n    def size(self):\n        return 1\n    def go(self):\n        return si¦ze()"),
    (.typeScript, [[3, 5]], "class A {\n  load() {\n  }\n  go() {\n    lo¦ad()\n  }\n}"),
    (.typeScript, [], "const api = {\n  load() {\n  },\n  go() {\n    lo¦ad()\n  },\n}"),
    // A parameter comes before a field or another function's variable of the same name.
    (.cSharp, [], "class A {\n    private readonly string name;\n    public A(string «name») { this.name = na¦me; }\n}"),
    (.cSharp, [], "class A {\n    private string «name» = \"\";\n    public void Go(string other) { Use(na¦me); }\n}"),
    (.php, [], "<?php\nclass A {\n  private $items = [];\n  function set($«items») { $this->items = $it¦ems; }\n}"),
    (.dart, [], "class A {\n  final String name = '';\n  void go(String «name») { print(na¦me); }\n}"),
    (.c, [], "static int size = 3;\nint go(int «size»)\n{\n    return si¦ze;\n}"),
    (.c, [], "static int «size» = 3;\nstruct point *make(int x) {\n    return si¦ze;\n}"),
    (.cpp, [], "class A : public B {\n    int size = 3;\n    A(int «size», int x)\n        : B(x), size(size) {\n        use(si¦ze);\n    }\n};"),
    (.ruby, [], "def first\n  user = find\n  user\nend\n\ndef second(«user»)\n  us¦er.name\nend"),
    (.ruby, [], "def first\n  user = find\nend\ndef second\n  us¦er.name\nend"),
    (.ruby, [], "def go(«user»)\n  if user\n    name = 1\n  else\n    us¦er.name\n  end\nrescue\n  nil\nend"),
    (.ruby, [], "users.each do |«user»|\n  puts us¦er\nend"),
    (.ruby, [], "users.each do |user|\n  puts user\nend\nputs us¦er"),
    (.ruby, [], "users.map { |«user»| us¦er.name }"),
    (.lua, [], "local function first()\n  local user = find()\nend\nlocal function second(«user»)\n  return us¦er.name\nend"),
    (.lua, [], "on('x', function(«event»)\n  use(ev¦ent)\nend)"),
    (.lua, [], "if a then\n  local size = 1\nend\nuse(si¦ze)"),
    // Out of a function in a callback, to the callback; and a callback's parameters.
    (.typeScript, [[3, 3]], "describe('x', () => {\n  let «db»\n  const load = () => { return d¦b.read() }\n})"),
    (.typeScript, [[3, 5]], "describe('x', () => {\n  let «db»\n  function save() {\n    d¦b.write()\n  }\n})"),
    (.javaScript, [], "const res = make()\napp.get('/', function (req, «res») { re¦s.send() })"),
    (.javaScript, [], "const «res» = make()\napp.get('/', function (req, res) { res.send() })\nuse(re¦s)"),
    (.typeScript, [], "describe('x', () => {\n  class Fake {\n    read() { return d¦b }\n  }\n  const other = 1\n})"),
    // A function in place, as far as its expression goes.
    (.typeScript, [], "class A {\n  handle = («event») => ev¦ent.id\n}"),
    (.typeScript, [], "class A {\n  handle = (event) => event.id\n  other = ev¦ent\n}"),
    (.typeScript, [], "export const names = items.map(«item» =>\n  item.a\n    + ite¦m.name)"),
    (.typeScript, [], "export const names = items.map(item => item.name, ite¦m)"),
    (.typeScript, [], "export const f = item => item.name\nuse(ite¦m)"),
    (.typeScript, [], "export const f = async «item» => {\n  await 1\n  use(ite¦m)\n}"),
    (.kotlin, [[1, 1]], "fun area(«w»: Int) = items.map { x -> x * ¦w }"),
    (.kotlin, [], "class A(val size: Int) {\n    val twice = run {\n        val «half» = 1\n        hal¦f\n    }\n}"),
    (.kotlin, [], "class A(val «size»: Int) {\n    val twice = si¦ze * 2\n}"),
    (.kotlin, [[2, 4]], "data class A(val size: Int)\nfun go() {\n    val «half» = 1\n    use(hal¦f)\n}"),
    (.java, [[2, 5]], "class A {\n    void go() {\n        items.forEach((a, «b») -> {\n            use(¦b);\n        });\n    }\n}"),
    // A lambda's parameter right after its arrow.
    (.java, [[2, 4]], "class A {\n    void go(List<Row> rows) {\n        rows.map(«name» -> na¦me.a());\n    }\n}"),
    (.java, [[2, 4]], "class A {\n    void go(List<Row> rows) {\n        rows.reduce((a, «b») -> ¦b.a());\n    }\n}"),
    (.kotlin, [[1, 3]], "fun go(rows: List<Row>) {\n    rows.map { «name» -> na¦me.a() }\n}"),
    // A lambda after `:` or another arrow is one too.
    (.java, [[2, 4]], "class A {\n    void go(boolean on) {\n        F f = on ? null : («name») -> g(na¦me);\n    }\n}"),
    (.java, [[2, 4]], "class A {\n    void go() {\n        F f = a -> («name») -> g(a, na¦me);\n    }\n}"),
    (.java, [[2, 6]], "class A {\n    F go(Kind kind) {\n        return switch (kind) {\n            case ONE -> (a, «name») -> { return g(na¦me); };\n        };\n    }\n}"),
    (.kotlin, [[1, 3]], "fun go(rows: List<Row>) {\n    rows.map { a -> { «name» -> g(a, na¦me) } }\n}"),
    (.kotlin, [[1, 5]], "fun go(kind: Int) {\n    when (kind) {\n        1 -> { «name»: Int -> g(na¦me) }\n    }\n}"),
    (.kotlin, [[1, 6]], "fun go(«name»: String, a: Any) {\n    when (a) {\n        is Int -> na¦me\n        else -> a\n    }\n}"),
    (.rust, [[1, 3]], "fn go(a: u8, name: u8) {\n    use_it(a | name | 3);\n    let x = |b| b + 1; use_it(¦b);\n}"),
    (.php, [], "<?php\n$names = array_map(fn($«item») => $it¦em->name, $items);"),
    (.python, [[1, 2]], "def go(items):\n    return sorted(items, key=lambda «item»: ite¦m.name)"),
    (.python, [[1, 4]], "def go(items):\n    def one(item):\n        return item\n    return ite¦m"),
    (.python, [[1, 5], [3, 5]], "def go(«items»):\n    first = 1\n    def one(item):\n        \"\"\"\nitems\n        \"\"\"\n        return ite¦ms"),
    // A call before a body isn't its function.
    (.rust, [[1, 5]], "fn go(«path»: &str) {\n    for row in query([path], 1) {\n        use_it(pat¦h);\n    }\n}"),
    (.swift, [[1, 5]], "func go(«path»: String) {\n    if query(path: other) {\n        use(pat¦h)\n    }\n}"),
    (.go, [[1, 5]], "func (s *Store) Go(ctx context.Context, «id» string) (int, error) {\n\tfor _, a := range read(id, ctx) {\n\t\tuse(i¦d)\n\t}\n}"),
    (.go, [], "var handler = wrap(func(w http.ResponseWriter, «r» *http.Request) {\n\tuse(¦r)\n})"),
    // What an object taken apart names, and what it doesn't.
    (.typeScriptReact, [[1, 3]], "function Row({ data: «user», size }: Props) {\n  return use¦r\n}"),
    (.typeScriptReact, [[1, 3]], "function Row({ data: user }: Props) {\n  return dat¦a\n}"),
    (.typeScriptReact, [[1, 3]], "function Row({ «user» }: { user: User }) {\n  return use¦r\n}"),
    (.typeScript, [], "items.map(({ data: «user» }) => use¦r.name)"),
    // A quote in a regular expression isn't a string's.
    (.typeScript, [[1, 7]], "function go(a) {\n  const «name» = a\n  if (/\"/.test(a)) {\n    b()\n  }\n  return na¦me\n}"),
    (.typeScript, [[1, 7]], "function go(a) {\n  const «name» = a / 2\n  if (a.match(/[\"'/{]/)) {\n    b(a / 2)\n  }\n  return na¦me\n}"),
    (.typeScriptReact, [[1, 5]], "function go(«a») {\n  return <p>\n    <A b={a} /> <br /> {¦a}\n  </p>\n}"),
] as [(FileLanguage, [[Int]], String)])
func namesInAWholeFile(_ language: FileLanguage, _ functions: [[Int]], _ text: String) {
    var m = marked(text)
    // PHP's names have their "$".
    if language == .php, let wanted = m.wanted { m.wanted = NSRange(location: wanted.location - 1, length: wanted.length + 1) }
    let name = m.text.name(at: NSRange(location: m.cursor, length: 0), language: language)!
    let found = m.text.localDefinition(of: name, language: language, outline: outline(language, functions.map { $0[0]...$0[1] }))
    #expect(found == m.wanted, "\(language), “\(name.name)” in \(text): \(found.map { m.text.text.substring(with: NSRange(location: 0, length: $0.location)) } ?? "nothing")")
}

/// The ways to name something that no single line tells: over several lines, taken apart,
/// without braces, at the top of a file.
@Test(arguments: [
    (FileLanguage.swift, [[1, 3]], "func go() {\n    items.map { «item» -> String in ite¦m.name }\n}"),
    (.typeScript, [[1, 3]], "function go(«id», b) {\n  save(url(id), { i¦d, a: 1 })\n}"),
    (.typeScript, [[1, 3]], "function go(«key») {\n  return useQuery(keyOf(key), { enabled: !!ke¦y })\n}"),
    (.typeScript, [[1, 4]], "function go(a) {\n  const «width» = a\n  return size(width) || { wid¦th }\n}"),
    (.typeScript, [[1, 3]], "async function go(«ids»: Id[]): Promise<{ done: Map<Id, string>; left: Id[] }> {\n  return read(id¦s)\n}"),
    (.typeScript, [[1, 4]], "const go =\n  («type»: string) =>\n  (name = \"a\") => {\n    use(ty¦pe)\n  }"),
    (.typeScript, [], "const isA = (item: B | A): item is ¦A => {\n  return true\n}"),
    (.rust, [[1, 3]], "fn go() {\n    walk(&|«node»| visit(no¦de));\n}"),
    (.rust, [[1, 3]], "fn go() {\n    walk(&mut |«node»| visit(no¦de));\n}"),
    (.javaScript, [], "const { «h», render } = window.preact\nrender(¦h)"),
    (.typeScript, [], "for (const «file» of files) {\n  read(fil¦e)\n}"),
    (.python, [], "if __name__ == \"__main__\":\n    «options» = parse()\n    run(optio¦ns)"),
    (.python, [], "for «path» in paths:\n    read(pat¦h)"),
    (.ruby, [], "def go(a)\n  items.each_with_object(a,\n    b) do |«value», options|\n    use(val¦ue)\n  end\nend"),
    (.ruby, [], "create_table :users,\n  force: true do |«t»|\n  ¦t.string :name\nend"),
    (.ruby, [], "def go(«name»)\n  text = <<EOS\nHello (\nEOS\n  use(na¦me, text)\nend"),
    (.ruby, [], "def go(«name»)\n=begin\nits (name\n=end\n  use(na¦me)\nend"),
    (.ruby, [], "# one, two,\ndef go(«name»)\n  a = b =~ /[(]/\n  use(na¦me)\nend"),
    (.ruby, [], "users.where(a: 1)\n  .each do |«user»|\n  us¦er.save\nend"),
    (.ruby, [], "def go «name», *others\n  @name = na¦me\nend"),
    (.typeScript, [], "const useTheme = () => useContext(Theme¦Context)"),
    (.typeScriptReact, [], "const Heading = () => (\n  <h1 style={heading¦Style}>A</h1>\n)"),
    (.typeScript, [[1, 3], [2, 2]], "function go(«id») {\n  const load = () => get(i¦d)\n}"),
    (.typeScriptReact, [], "const Item = React.forwardRef((\n  { className, ...props },\n  «ref»\n) => (\n  <Primitive.Item ref={re¦f} {...props} />\n))"),
    (.kotlin, [], "fun size() = count(ite¦ms)"),
    (.python, [], "def go(a): return use(oth¦er)"),
    (.javaScript, [[2, 5]], "let «ready» = false;\n(function go() {\n  assert(\n    rea¦dy, \"a\");\n})()"),
    (.python, [], "def go():\n    first, «second» = pair()\n    use(seco¦nd)"),
    (.python, [], "def go():\n    first = one(); «second» = two()\n    use(seco¦nd)"),
    (.python, [], "def go(a):\n    if («found» := a.b):\n        return fou¦nd"),
    (.python, [], "def go(a):\n    return [ite¦m.name for «item» in a]"),
    (.python, [], "def go(a):\n    call(user=1)\n    return us¦er"),
    (.swift, [[1, 4]], "func go() {\n    let (first, «second») = pair()\n    use(seco¦nd)\n}"),
    (.swift, [[1, 4]], "func go() {\n    let first = one(1, 2), «second» = two()\n    use(seco¦nd)\n}"),
    (.swift, [[1, 3]], "func go() {\n    for (index, «item») in items { use(ite¦m) }\n}"),
    (.rust, [[1, 4]], "fn go() {\n    let (first, «second») = pair();\n    use_it(seco¦nd);\n}"),
    (.rust, [[1, 5]], "fn go(a: A) {\n    match a {\n        Some(«item») => ite¦m.go(),\n    }\n}"),
    (.kotlin, [[1, 4]], "fun go() {\n    val (first, «second») = pair()\n    use(seco¦nd)\n}"),
    (.typeScript, [[1, 7]], "function go() {\n  const {\n    a,\n    b: «name» = 1,\n  } = read()\n  use(nam¦e)\n}"),
    (.swift, [[1, 3]], "func go(«path»: String?) {\n    if let path = pat¦h { use(path) }\n}"),
    (.swift, [[1, 3]], "func go(path: String?) {\n    if let «path» = path, pat¦h.isEmpty { use(path) }\n}"),
    (.rust, [[1, 3]], "fn go(«path»: Option<P>) {\n    if let Some(path) = pat¦h {}\n}"),
    (.go, [[1, 3]], "func go(«ctx» Context) {\n\tctx, cancel := with(ct¦x)\n}"),
    (.swift, [[1, 4]], "func go(«value»: Int?) {\n    if let value { use(value) }\n    use(val¦ue)\n}"),
    (.go, [[1, 6]], "func go() {\n\t«err» := one()\n\tif err := two(); err != nil {\n\t}\n\tuse(er¦r)\n}"),
    (.go, [[1, 5]], "func go() {\n\tfor _, «test» := range []struct{ a int }{{1}, {2}} {\n\t\tuse(tes¦t)\n\t}\n}"),
    (.python, [], "def go(«item»):\n    \"\"\"Looks for item in the list.\"\"\"\n    return ite¦m"),
    (.python, [], "def go(a):\n    # Only for a.\n    «item» = 1\n    return ite¦m"),
    (.typeScript, [[1, 8]], "function go({\n  a,\n  // the name, name of it\n  «name» = 1,\n}: { a: A; name: number }) {\n  use(a)\n  return nam¦e\n}"),
] as [(FileLanguage, [[Int]], String)])
func namesSaidInOtherWays(_ language: FileLanguage, _ functions: [[Int]], _ text: String) {
    let m = marked(text)
    let name = m.text.name(at: NSRange(location: m.cursor, length: 0), language: language)!
    let found = m.text.localDefinition(of: name, language: language, outline: outline(language, functions.map { $0[0]...$0[1] }))
    #expect(found == m.wanted, "\(language), “\(name.name)” in \(text): \(found.map { m.text.text.substring(with: NSRange(location: 0, length: $0.location)) } ?? "nothing")")
}

/// Code in strings, brackets and names that aren't code, Python's parentheses.
@Test(arguments: [
    (FileLanguage.typeScript, [], "const Button = styled.button`\n  color: ${({ «theme» }) => the¦me.color};\n`"),
    (.typeScript, [], "const list = `<ul>${items.map((«item») => `<li>${ite¦m.name}</li>`).join('')}</ul>`"),
    (.typeScript, [], "const list = `${items.map((item) => {\n  const «total» = item.a\n  return tota¦l\n})}`"),
    (.typeScript, [[2, 2]], "const link = (on) => `<p>${\n  on\n    ? `https://a.b \"`\n    : ''\n}</p>`\nfunction go(«id») { return read(i¦d) }"),
    (.swift, [[1, 3]], "func go() {\n    print(\"\\(items.map { «item» in ite¦m.name })\")\n}"),
    (.swift, [[1, 3]], "func go(«item»: Item) {\n    print(#\"\\(item) \" \\#(ite¦m.name)\"#)\n}"),
    (.ruby, [], "def go(items)\n  \"#{items.map { |«item»| ite¦m.name }}\"\nend"),
    (.dart, [], "final all = '${items.map((«item») => ite¦m.name)}';"),
    (.cSharp, [], "class A {\n    string Go() { return $\"{{ {items.Select(«item» => ite¦m.Name)} }}\"; }\n}"),
    (.python, [], "def go(items):\n    return f\"{{ {', '.join(item.name for «item» in items if ite¦m)} }}\""),
    (.rust, [[2, 2]], "const A: &str = r#\"{\"packages\": [\"a/*\"]}\"#;\nfn go(«path»: &str) { use_it(pat¦h); }"),
    (.rust, [[3, 3]], "const A: &str = \"one {\n  two (\";\nfn go(«path»: &str) { use_it(pat¦h); }"),
    (.cpp, [], "const char *a = R\"x({ \" )x\";\nvoid go(int «path») { use(pat¦h); }"),
    (.cSharp, [], "class A {\n    string a = @\"c:\\\";\n    void Go(string «path») { Use(pat¦h); }\n}"),
    (.typeScriptReact, [[2, 2]], "const Text = () => <code>src/**</code>\nfunction Go({ «id» }) { return <b>{i¦d}</b> }"),
    (.typeScriptReact, [[1, 4]], "function Go({ «id» }) {\n  const a = <p>See https://a.b/{x}</p>\n  return <b>{i¦d}</b>\n}"),
    (.swift, [[1, 4]], "func go() {\n    let «start» = \"(\"\n    text.contains(star¦t)\n}"),
    (.python, [], "def go():\n    start = 0\n    «start» = '('\n    text.find(star¦t)"),
    (.python, [], "def go():\n    «pattern» = re.compile(r\"\\((.*)\")\n    patte¦rn.match(text)"),
    (.python, [], "def go():\n    «start» = 1  # (see below\n    text.find(sta¦rt)"),
    (.go, [[1, 4]], "func go() {\n\t«start» := '['\n\tuse(star¦t)\n}"),
    (.kotlin, [[1, 4]], "fun go() {\n    val «start» = \"(\"\n    use(star¦t)\n}"),
    (.ruby, [], "def go\n  «start» = /\\(/\n  use(star¦t)\nend"),
    (.python, [], "def go(«name»):\n    name = f\"a {nam¦e}\""),
    (.python, [], "def go(rows):\n    for i, (key, «value») in enumerate(rows):\n        use(val¦ue)"),
    (.python, [], "def go(rows):\n    for («key», value) in rows:\n        use(ke¦y)"),
    (.python, [], "def go(rows):\n    (key, «value») = rows\n    use(val¦ue)"),
    (.python, [], "def go(«value», rows):\n    call(key, value=1)\n    use(\n        rows,\n        value=2)\n    use(val¦ue)"),
    (.python, [], "def go(«row», rows):\n    names = [row.name for row in rows]\n    use(ro¦w)"),
    (.python, [], "def go(«row», rows):\n    names = {row: 1 for row in rows}\n    use(ro¦w)"),
    (.typeScript, [[1, 5]], "function go() {\n  const { «data» } = useNew()\n  // const { data } = useOld()\n  return dat¦a.id\n}"),
    (.swift, [[1, 5]], "func go() {\n    let («first», second) = a()\n    // let (first, second) = b()\n    use(firs¦t)\n}"),
    (.go, [[1, 5]], "func go(«done» int) {\n\tif done := func() bool { return true }(); done {\n\t}\n\tuse(don¦e)\n}"),
    (.go, [[1, 4]], "func go() {\n\tif «done» := func() bool { return true }(); done {\n\t\tuse(don¦e)\n\t}\n}"),
    (.typeScript, [], "function go(«ids»: Id[]): Promise<{ done: Map<Id, string>; left: Id[] }> {\n  return read(id¦s)\n}"),
    (.typeScript, [], "function go(«id»: Id, a) {\n  return a ? url(id) : { i¦d }\n}"),
    (.python, [], "def go(rows):\n    for «item», options in rows:\n        def make(\n            *args: Any,\n            item: Callable[..., Any] = item,\n        ) -> Any:\n            return 1\n        use(ite¦m)"),
    (.python, [], "def go(«options»):\n    def make(\n        options: dict[str, Any] = opt¦ions,\n    ):\n        return 1"),
    (.ruby, [], "item.class_eval(<<-EOC, __FILE__)\n  def to_feed(«feed», current)\n    fe¦ed.add(current)\n  end\nEOC"),
    (.ruby, [], "def go(«name»)\n  item.class_eval(<<-EOC, __FILE__)\n    def to_#{na¦me}(feed)\n    end\n  EOC\nend"),
    (.ruby, [], "feed = 1\ndef go(«name»)\n  a = <<-EOC\n    name = 1\n  EOC\n  use(na¦me)\nend"),
    (.rust, [[1, 4]], "fn go() {\n    write(r#\"\nfn go(«id»: Id) { use_it(i¦d) }\n\"#);\n}"),
    (.ruby, [], "def go(«name»)\n  a = find($', 1)\n  b = %( it's #1 (of 2)\n  use(na¦me)\nend"),
    (.ruby, [], "def go(«name»)\n  b = %(it's #1 (of 2))\n  use(na¦me)\nend"),
    (.swift, [[4, 6]], "/* For example:\n   func go(id: Int) {}\n*/\nfunc go(«id»: Int) {\n    use(i¦d)\n}"),
] as [(FileLanguage, [[Int]], String)])
func namesAroundStringsAndComments(_ language: FileLanguage, _ functions: [[Int]], _ text: String) {
    let m = marked(text), name = m.text.name(at: NSRange(location: m.cursor, length: 0), language: language)!
    let found = m.text.localDefinition(of: name, language: language, outline: outline(language, functions.map { $0[0]...$0[1] }))
    #expect(found == m.wanted, "\(language), “\(name.name)” in \(text): \(found.map { m.text.text.substring(with: NSRange(location: 0, length: $0.location)) } ?? "nothing")")
}

/// What is being typed, or stands between a name and its use: a string or a bracket left
/// open above, a loop's own braces, text that only looks like code.
@Test(arguments: [
    (.rust, [[1, 3], [5, 8]], "fn one() {\n    let a = \"abc;\n}\n\nfn go(«name»: &str) {\n    let b = \"x\";\n    use_it(na¦me, \"y\");\n}"),
    (.rust, [[1, 5]], "fn go(«name»: &str) {\n    let a = \"one {\n        two\", b = \"(\";\n    let c = '\"';\n    use_it(na¦me);\n}"),
    (.python, [], "def go(payload):\n    number = payload[\"n\n    «base» = None\n    return ba¦se"),
    (.python, [], "def go(payload):\n    number = read(payload\n    for «item» in number:\n        use(it¦em)"),
    (.python, [], "def go(«user»):\n    number = read(\n        user=1,\n        name=us¦er)"),
    (.python, [], "def go(«user»):\n    number = read(1,\n    user=1, name=2)\n    return us¦er"),
    (.java, [[1, 4]], "int go(String name) {\n    int «start» = name.indexOf(\"${\");\n    int end = name.indexOf(\"}\", sta¦rt);\n}"),
    (.java, [[1, 5]], "void go(String text) {\n    String «name» = text;\n    if (text.startsWith(\"${\")) {\n        use(1);\n    }\n    use(na¦me);\n}"),
    (.java, [[1, 6]], "void go(String name) {\n    int «start» = 0;\n    while ((start = name.indexOf(\"${\", start)) >= 0) {\n        start++;\n    }\n    use(name, 1);\n    use(sta¦rt);\n}"),
    (.kotlin, [[1, 3]], "fun go(«name»: String) {\n    use(\"${read(\"(\", na¦me)}\")\n}"),
    (.typeScript, [], "export function go() {\n  for (const «item» of [{ a: 1 }, { a: 2 }]) {\n    use(it¦em);\n  }\n}"),
    (.typeScript, [], "export function go() {\n  for (const «item» of [\n    { a: 1 },\n    { a: 2 },\n  ]) {\n    use(it¦em);\n  }\n}"),
    (.typeScript, [], "export function go(«item»: Item) {\n  for (const item of [{ a: 1 }]) {\n    use(item);\n  }\n  use(it¦em);\n}"),
    (.typeScript, [], "export function go() {\n  for (let «i» = 0, o = {}; i < 9; i++) {\n    use(¦i);\n  }\n}"),
    (.java, [[1, 5]], "void go() {\n    for (String «name» : new String[] {\"a\", \"b\"}) {\n        use(na¦me);\n    }\n}"),
    (.kotlin, [[1, 5]], "fun go(items: List<Item>) {\n    for («name» in items.map { it.a }) {\n        use(na¦me)\n    }\n}"),
    (.dart, [], "void go() {\n  for (final «item» in [{'a': 1}]) {\n    use(it¦em);\n  }\n}"),
    (.cSharp, [], "void Go() {\n    foreach (var «name» in new[] { \"a\" }) {\n        Use(na¦me);\n    }\n}"),
    (.cpp, [], "void go() {\n    for (auto «item» : {1, 2}) {\n        use(it¦em);\n    }\n}"),
    (.typeScript, [], "export function go() {\n  try { read(); } catch («error») /* never */ {\n    throw err¦or;\n  }\n}"),
    (.python, [], "def get[O: Options](self, «entry»: Entry[O]):\n    return ent¦ry"),
    (.python, [], "def go(«a», b):\n    return call([a for a in b], ¦a)"),
    (.python, [], "def go(«name»):\n    return call(\"for name in list\", na¦me)"),
    (.typeScriptReact, [], "export function Go({ items, name }: Props) {\n  return <p>{name}'s {items.map((«item») => <i>{it¦em.a}</i>)}</p>;\n}"),
    (.typeScriptReact, [], "export function Go({ items }: Props) {\n  return <p><b>Ann</b>'s {items.map((«item») => <i>{it¦em.a}</i>)}</p>;\n}"),
    (.lua, [], "function go()\n    local «text» = [[it's]]\n    use(te¦xt)\nend"),
    (.lua, [], "function go(«text»)\n    --[[ it's\n    local text = 1 ]]\n    use(te¦xt)\nend"),
] as [(FileLanguage, [[Int]], String)])
func namesBesideWhatIsUnfinished(_ language: FileLanguage, _ functions: [[Int]], _ text: String) {
    let m = marked(text), name = m.text.name(at: NSRange(location: m.cursor, length: 0), language: language)!
    let found = m.text.localDefinition(of: name, language: language, outline: outline(language, functions.map { $0[0]...$0[1] }))
    #expect(found == m.wanted, "\(language), “\(name.name)” in \(text): \(found.map { m.text.text.substring(with: NSRange(location: 0, length: $0.location)) } ?? "nothing")")
}

/// Texts in texts: hundreds of comments or heredocs that never end.
@Test func textsLeftOpenByTheHundred() throws {
    for (language, line, count) in [(FileLanguage.typeScript, "/* a", 3_000), (.swift, "/* a", 3_000), (.java, "/* a", 3_000), (.php, "/* a", 3_000), (.ruby, "a = <<EOS", 3_000),
                                    (.shell, "cat <<EOS", 3_000), (.ruby, "%(", 30_000), (.typeScript, "a/**", 30_000), (.swift, "#", 60_000),
                                    (.python, "read([" + String(repeating: "a_long_name, ", count: 14) + "1", 300), (.python, "read(\n" + String(repeating: "abcdefghij", count: 15), 300)] {
        let separator = line == "#" ? "" : "\n"
        let text = "function go(name) {\n" + Array(repeating: line, count: count).joined(separator: separator) + "\nuse(name)\n"
        let editing = EditorText(text as NSString, lines: LineStartIndex(text))
        let name = try #require(editing.name(at: NSRange(location: (text as NSString).length - 4, length: 0), language: language))
        let took = processorTime { _ = editing.localDefinition(of: name, language: language, outline: FileSymbols(symbols: [], isSupported: false)) }
        #expect(took < .seconds(2), "\(language) \(line): \(took)")
    }
}

/// Thousands of functions on one line, as in a minified file.
@Test func aLongLineOfFunctions() {
    let text = String(repeating: "(c)=>c,", count: 2_500) + "(d)=>c", editing = EditorText(text as NSString, lines: LineStartIndex(text))
    let took = processorTime { _ = editing.localDefinition(of: editing.name(at: NSRange(location: editing.length - 1, length: 0), language: .javaScript)!, language: .javaScript, outline: outline(.javaScript, [])) }
    #expect(took < .seconds(2))
}

/// At the top of a file the outline's own symbols come first: what it lists isn't looked for.
@Test func whatTheOutlineLists() {
    let m = marked("const «name» = 1\nuse(na¦me)"), name = m.text.name(at: NSRange(location: m.cursor, length: 0), language: .typeScript)!
    func found(_ symbols: [SourceSymbol]) -> NSRange? { m.text.localDefinition(of: name, language: .typeScript, outline: FileSymbols(symbols: symbols, isSupported: true)) }
    #expect(found([]) == m.wanted)
    #expect(found([SourceSymbol(name: "name", kind: "constant", line: 1, endLine: 1)]) == nil)
}

/// Which `{ … }` is a class's or the like, by the text before it.
@Test func bodiesOfTypes() {
    func isType(_ patterns: SourcePatterns, _ text: String) -> Bool { patterns.isType(text) }
    for text in ["public final class A<T>: B, C ", "@MainActor\nstruct A: View ", "extension A where T == Int ", "struct A<T>: B\n    where T: C\n", "import Foundation\n\n@available(macOS 14, *) private enum A ", "actor A"] {
        #expect(isType(.swift, text), "\(text)")
    }
    for text in ["class func make() ", "func go(type: Int) -> A ", "let type = 1\nif type == 2 ", "for actor in actors ", "init(class: Int) ", "switch type "] { #expect(!isType(.swift, text), "\(text)") }
    for text in ["export default class extends A ", "export interface A<T> extends B ", "type A = B & ", "type A =\n  | ", "declare global ", "abstract class A\n  extends B\n  implements C\n"] { #expect(isType(.script, text), "\(text)") }
    for text in ["type A = string\ndescribe('x', () => ", "type F = (e: Event) => void\n\nfunction go() ", "type = 3\nif (x) ", "module.exports = ", "const type = "] { #expect(!isType(.script, text), "\(text)") }
    #expect(isType(.jvm, "@Entity(name = \"a\")\npublic class A\n    extends B<C>\n") && isType(.jvm, "class A(\n  val a: Int,\n) : B() ") && isType(.jvm, "companion object "))
    #expect(!isType(.jvm, "data class A(val a: Int)\nfun go() ") && !isType(.jvm, "val a = object : B() ") && !isType(.jvm, "new Runnable() "))
    #expect(isType(.rust, "#[derive(Debug)]\npub(crate) struct A ") && isType(.rust, "impl<T> A for B<T> ") && isType(.rust, "mod tests ") && !isType(.rust, "fn go() -> impl Fn() "))
    #expect(isType(.go, "type A struct ") && !isType(.go, "type F func(a int)\nfunc go() "))
    #expect(isType(.c, "typedef struct ") && isType(.c, "class A : public B ") && isType(.c, "template <typename T> class A ") && !isType(.c, "static struct point make(int x)\n") && !isType(.c, "struct point a = "))
    #expect(isType(.cSharp, "[Serializable] public sealed record A(int B) : C ") && !isType(.cSharp, "public new void Go() "))
}

@Test(arguments: [FileLanguage.c, .php, .java, .typeScript, .python, .ruby]) func aLongTextIsReadOnce(_ language: FileLanguage) {
    // Words without a definition, which every line could begin.
    let text = String(repeating: "alpha beta gamma\n\n   \ndelta epsilon $zeta ", count: 20_000) + "\nthing"
    let editing = editor(text)
    let name = editing.name(at: NSRange(location: editing.length, length: 0), language: language)!
    var found: NSRange? = nil
    let took = processorTime { found = editing.localDefinition(of: name, language: language, outline: FileSymbols(symbols: [], isSupported: false)) ?? editing.anyDefinition(of: name, language: language) }
    #expect(found == nil && took < .seconds(4), "\(language): \(took)")
}

/// Lines that define `thing`, and lines that only use it, as the search reads them.
@Test(arguments: [
    (FileLanguage.swift, ["func thing() {", "    static let thing = 1", "case thing(Int)", "actor thing {", "func thing<T>(_ a: T)"], ["thing()", "let a = thing", "other.thing = 1", "func things()"]),
    (.typeScript, ["export async function thing(a) {", "const thing = () => 1", "  private async thing(a: string): Promise<void> {", "  thing() {", "export type thing = 1", "const { a, thing } = b"],
     ["  thing();", "return thing(a)", "const other = thing", "  thing(a, b)", "  thing(() => {", "  thing(async (a) => {", "  thing(function () {", "  thing(a, function (b) {", "  thing({", "  if (thing(a)) {"]),
    (.python, ["def thing(self):", "    async def thing():", "class thing:", "thing = 1", "thing: int = 1", "import a as thing"], ["thing()", "if thing == 1:", "x = thing"]),
    (.go, ["func (s *S) thing() {", "func thing[T any](a T) {", "type thing struct {", "\tthing := 1", "\tthing, err := f()"], ["\tthing()", "\ta := thing", "\ts.thing = 1"]),
    (.rust, ["pub fn thing<T>(a: T) {", "pub(crate) struct thing;", "let mut thing = 1;", "macro_rules! thing {"], ["thing();", "let a = thing;", "use a::thing;"]),
    (.java, ["public class thing {", "    private static int thing(String a) {", "    int thing = 1;", "    private final Map<String, Integer> thing;", "    void thing()"],
     ["    thing();", "    return thing;", "    a = thing(b);", "    return thing(a);", "    return thing(", "    throw new thing(a", "    new thing(a) {", "    case A: return thing(a", "    } else thing(a", "    else thing(a"]),
    (.kotlin, ["data class thing(val a: Int)", "fun String.thing(): Int {", "val thing by lazy {"], ["thing()", "val a = thing", "    return thing(a)", "    return thing(a) {", "    throw thing(a)"]),
    (.cSharp, ["public record thing(int A);", "    public async Task<int> thing(int a)", "    public int thing { get; set; }", "    int thing(int a) => a;", "    public new void thing(int a)"], ["    thing();", "    var a = thing;", "    await thing(a", "    return new thing(a", "    return await thing(a) {"]),
    (.cpp, ["class thing : public Base {", "#define thing 1", "int Foo::thing(int a) {", "static int thing(void)", "typedef struct a thing;"], ["  thing();", "  return thing(a);", "  a = thing;", "return thing(a", "else thing(a)", "  return thing = 1"]),
    (.objectiveC, ["- (void)thing:(int)a {", "@interface thing : NSObject"], ["[self thing];"]),
    (.ruby, ["def thing", "  def self.thing(a)", "class thing", "attr_reader :a, :thing", "@thing = 1"], ["thing(1)", "a = thing"]),
    (.php, ["public function thing()", "class thing"], ["$this->thing();"]),
    (.dart, ["class thing {", "  Future<int> thing() async {", "  final thing = 1;"], ["  thing();"]),
    (.lua, ["function M.thing(a)", "local function thing()", "local thing = 1"], ["thing()"]),
    (.shell, ["thing() {", "function thing {", "export thing=1", "local -r thing=1"], ["thing a", "echo $thing"]),
    (.graphQL, ["type thing {", "query thing($a: Int) {"], ["  a: thing"]),
    (.proto, ["message thing {", "  rpc thing(A) returns (B);"], ["  thing a = 1;"]),
])
func linesThatDefineAName(_ language: FileLanguage, _ defining: [String], _ using: [String]) throws {
    let patterns = try #require(SourcePatterns(language))
    let expression = try NSRegularExpression(pattern: patterns.definition(of: "thing"))
    func found(_ line: String) -> String? {
        guard patterns.defines("thing", in: line) else { return nil }
        return expression.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)).flatMap { match in
            (1..<match.numberOfRanges).map { match.range(at: $0) }.first { $0.location != NSNotFound }.map((line as NSString).substring(with:))
        }
    }
    for line in defining { #expect(found(line) == "thing", "\(language) should define: \(line)") }
    for line in using { #expect(found(line) == nil, "\(language) only uses: \(line)") }
}

@Test func definitionsAnywhereInTheText() {
    let m = marked("let «a» = 1\nfunc b() {}\nuse(¦a)\nlet a = 2")
    let name = m.text.name(at: NSRange(location: m.cursor, length: 0), language: .swift)!
    #expect(m.text.anyDefinition(of: name, language: .swift) == m.wanted)
    let below = marked("use(¦a)\nlet «a» = 2\nlet a = 3")
    #expect(below.text.anyDefinition(of: below.text.name(at: NSRange(location: below.cursor, length: 0), language: .swift)!, language: .swift) == below.wanted)
}

@Test func symbolReplies() throws {
    let file = try JSONDecoder().decode(FileSymbols.self, from: Data(#"{"status":"complete","symbols":[["A","class",1,9,null],["run","method",2,5,"A"]],"limited":"too_many"}"#.utf8))
    #expect(file.symbols == [SourceSymbol(name: "A", kind: "class", line: 1, endLine: 9), SourceSymbol(name: "run", kind: "method", line: 2, endLine: 5, container: "A")])
    #expect(file.isLimited && file.isSupported && file.holding(line: 3)?.name == "run" && file.holding(line: 7)?.name == "A" && file.holding(line: 10) == nil)
    #expect(try !JSONDecoder().decode(FileSymbols.self, from: Data(#"{"status":"unsupported"}"#.utf8)).isSupported)
    let found = try JSONDecoder().decode(SymbolFindResult.self, from: Data(#"{"status":"complete","truncated":true,"matches":[{"id":"YQ==","path":"a","name":"run","kind":"method","line":2,"end_line":5,"container":null}]}"#.utf8))
    #expect(found.truncated && found.matches == [SymbolPlace(fileID: "YQ==", path: "a", name: "run", kind: "method", line: 2, endLine: 5)])
    #expect(SymbolPlace.distinct(found.matches + found.matches).count == 1)
    #expect(try JSONDecoder().decode(SymbolFindResult.self, from: Data(#"{"status":"none"}"#.utf8)).matches.isEmpty)
}

@Test func whichDefinitionsAreMeant() {
    func place(_ file: String, _ line: Int, _ container: String? = nil) -> SymbolPlace { SymbolPlace(fileID: file, path: file, name: "run", kind: "method", line: line, container: container) }
    let own = [place("a", 3)], other = [place("b", 1, "App.Job"), place("c", 9, "Task")]
    #expect(DefinitionChoice.pick(own: own, project: other, access: .plain) == own)
    #expect(DefinitionChoice.pick(own: own, project: other, access: .own) == own)
    #expect(DefinitionChoice.pick(own: [], project: other, access: .plain) == other)
    // Another's member: anyone's, or the type's named before the point.
    #expect(DefinitionChoice.pick(own: own, project: other, access: .member("job")) == own + other)
    #expect(DefinitionChoice.pick(own: own, project: other, access: .member("Job")) == [other[0]])
    #expect(DefinitionChoice.leaving(own + other, fileID: "a", line: 3) == other && DefinitionChoice.leaving(own, fileID: "a", line: 3) == own)
    // The preview's lines: the whole definition, a few around a short one, twenty at most.
    let long = SymbolPlace(fileID: "a", path: "a", name: "run", line: 10, endLine: 90)
    #expect(DefinitionChoice.lines(of: place("a", 1), at: 1, count: 3) == 1...3 && DefinitionChoice.lines(of: place("a", 8), at: 8, count: 99) == 6...12)
    #expect(DefinitionChoice.lines(of: long, at: 12, count: 99) == 10...29)
    #expect(FileSymbols(symbols: [SourceSymbol(name: "f", kind: "function", line: 2, endLine: 9), SourceSymbol(name: "T", kind: "class", line: 1, endLine: 20),
                                  SourceSymbol(name: "g", kind: "method", line: 4, endLine: 6)]).functions(holding: 5) == [2...9, 4...6])
}
