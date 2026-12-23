@testable import AtlasCore
import Foundation
import Testing

// KB4: the name the cursor is on, where the text itself defines it, and the replies.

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
    func name(_ text: String) -> SourceName? { let m = marked(text); return m.text.name(at: NSRange(location: m.cursor, length: 0)) }
    #expect(name("let val¦ue = 1")?.name == "value")
    #expect(name("value¦")?.name == "value" && name("¦value")?.name == "value")
    #expect(name("$sco¦pe.x")?.name == "$scope" && name("a_1¦")?.name == "a_1" && name("größ¦e")?.name == "größe")
    #expect(name("1¦2") == nil && name("a + ¦ b") == nil && name("") == nil && name("( ¦ )") == nil)
    #expect(name("foo.ba¦r")?.access == .member("foo") && name("foo?.ba¦r")?.access == .member("foo") && name("Foo::ba¦r")?.access == .member("Foo"))
    #expect(name("p->ba¦r")?.access == .member("p") && name("call().ba¦r")?.access == .member(nil) && name("= .ba¦r")?.access == .member(nil))
    #expect(name("foo\n    .ba¦r")?.access == .member("foo") && name("self.ba¦r")?.access == .own && name("this.ba¦r")?.access == .own)
    #expect(name("0..<ba¦r")?.access == .plain && name("0...ba¦r")?.access == .plain && name("a ? b : ba¦r")?.access == .plain)
    let text = editor("one two")
    #expect(text.name(at: NSRange(location: 0, length: 3))?.name == "one" && text.name(at: NSRange(location: 0, length: 5)) == nil)
}

@Test func aNameNearALine() {
    let text = editor("foo\nfood foo\n\nbar.foo\nfoobar")
    #expect(text.occurrence(of: "foo", near: 2) == NSRange(location: 9, length: 3))
    #expect(text.occurrence(of: "foo", near: 3) == NSRange(location: 9, length: 3))
    #expect(text.occurrence(of: "foo", near: 5) == NSRange(location: 18, length: 3))
    #expect(text.occurrence(of: "foo", near: 99) == NSRange(location: 18, length: 3))
    #expect(text.occurrence(of: "none", near: 1) == nil && text.occurrence(of: "foo", near: 5, within: 0) == nil && text.occurrence(of: "", near: 1) == nil)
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
    let name = m.text.name(at: NSRange(location: m.cursor, length: 0))!
    let found = m.text.localDefinition(of: name, language: language, functions: [1...m.text.lineCount])
    #expect(found == m.wanted, "\(language): \(found.map { m.text.text.substring(with: NSRange(location: 0, length: $0.location)) } ?? "nothing")")
}

@Test func whatIsNotAFunctionsOwn() {
    func found(_ language: FileLanguage, _ text: String) -> NSRange? {
        let m = marked(text)
        return m.text.localDefinition(of: m.text.name(at: NSRange(location: m.cursor, length: 0))!, language: language, functions: [1...m.text.lineCount])
    }
    // A parameter's type, another's member, a call, and what comes after the cursor.
    #expect(found(.swift, "func go(value: Value) { let x = Val¦ue() }") == nil)
    #expect(found(.typeScript, "function go(v: Item) { return make<Ite¦m>(v) }") == nil)
    #expect(found(.java, "void go(Item item) { return new Ite¦m(); }") == nil)
    #expect(found(.swift, "func go(name: String) { other.nam¦e }") == nil)
    #expect(found(.swift, "func go() { helpe¦r()\n let helper = 1 }") == nil)
    #expect(found(.plainText, "let a = ¦a") == nil)
    // The nearest function around the cursor comes first, then the one around it.
    let nested = marked("func outer(«a»: Int, b: Int) {\n    func inner(b: Int) {\n        use(¦a, b)\n    }\n}")
    let name = nested.text.name(at: NSRange(location: nested.cursor, length: 0))!
    #expect(nested.text.localDefinition(of: name, language: .swift, functions: [1...5, 2...4]) == nested.wanted)
}

/// Lines that define `thing`, and lines that only use it, as the search reads them.
@Test(arguments: [
    (FileLanguage.swift, ["func thing() {", "    static let thing = 1", "case thing(Int)", "actor thing {", "func thing<T>(_ a: T)"], ["thing()", "let a = thing", "other.thing = 1", "func things()"]),
    (.typeScript, ["export async function thing(a) {", "const thing = () => 1", "  private async thing(a: string): Promise<void> {", "  thing() {", "export type thing = 1", "const { a, thing } = b"],
     ["  thing();", "return thing(a)", "const other = thing", "  thing(a, b)"]),
    (.python, ["def thing(self):", "    async def thing():", "class thing:", "thing = 1", "thing: int = 1", "import a as thing"], ["thing()", "if thing == 1:", "x = thing"]),
    (.go, ["func (s *S) thing() {", "func thing[T any](a T) {", "type thing struct {", "\tthing := 1", "\tthing, err := f()"], ["\tthing()", "\ta := thing", "\ts.thing = 1"]),
    (.rust, ["pub fn thing<T>(a: T) {", "pub(crate) struct thing;", "let mut thing = 1;", "macro_rules! thing {"], ["thing();", "let a = thing;", "use a::thing;"]),
    (.java, ["public class thing {", "    private static int thing(String a) {", "    int thing = 1;", "    private final Map<String, Integer> thing;", "    void thing()"],
     ["    thing();", "    return thing;", "    a = thing(b);", "    return thing(a);"]),
    (.kotlin, ["data class thing(val a: Int)", "fun String.thing(): Int {", "val thing by lazy {"], ["thing()", "val a = thing"]),
    (.cSharp, ["public record thing(int A);", "    public async Task<int> thing(int a)", "    public int thing { get; set; }", "    int thing(int a) => a;"], ["    thing();", "    var a = thing;"]),
    (.cpp, ["class thing : public Base {", "#define thing 1", "int Foo::thing(int a) {", "static int thing(void)", "typedef struct a thing;"], ["  thing();", "  return thing(a);", "  a = thing;"]),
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
        expression.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)).flatMap { match in
            (1..<match.numberOfRanges).map { match.range(at: $0) }.first { $0.location != NSNotFound }.map((line as NSString).substring(with:))
        }
    }
    for line in defining { #expect(found(line) == "thing", "\(language) should define: \(line)") }
    for line in using { #expect(found(line) == nil, "\(language) only uses: \(line)") }
}

@Test func definitionsAnywhereInTheText() {
    let m = marked("let «a» = 1\nfunc b() {}\nuse(¦a)\nlet a = 2")
    let name = m.text.name(at: NSRange(location: m.cursor, length: 0))!
    #expect(m.text.anyDefinition(of: name, language: .swift) == m.wanted)
    let below = marked("use(¦a)\nlet «a» = 2\nlet a = 3")
    #expect(below.text.anyDefinition(of: below.text.name(at: NSRange(location: below.cursor, length: 0))!, language: .swift) == below.wanted)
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
