// Rule matching (ProxyRule.Matcher in AppProxyProvider.swift). Compiled as main.swift by run.sh.
import Foundation

func matcher(_ p: String, _ h: String, _ pt: String) -> ProxyRule.Matcher {
    ProxyRule.Matcher(ProxyRule(ruleId: 1, processNames: p, targetHosts: h, targetPorts: pt, ruleProtocol: .both, action: "DIRECT", enabled: true))
}
var fails = 0
func t(_ name: String, _ got: Bool, _ expected: Bool) { if got != expected { fails += 1; print("  FAIL \(name)") } else { print("  ok   \(name)") } }
func ts(_ name: String, _ got: String?, _ expected: String?) { if got != expected { fails += 1; print("  FAIL \(name)") } else { print("  ok   \(name)") } }

let chrome = ProxyRule.FlowProcess(bundleId: "com.google.Chrome", processName: "Google Chrome")
let curl = ProxyRule.FlowProcess(bundleId: "curl-abc", processName: "curl")

// process patterns
t("star", matcher("*", "*", "*").matchesProcess(chrome), true)
t("prefix glob must match the start only", matcher("chrome*", "*", "*").matchesProcess(chrome), false)
t("contains glob", matcher("*chrome*", "*", "*").matchesProcess(chrome), true)
t("exact name", matcher("curl", "*", "*").matchesProcess(curl), true)
t("list with spaces", matcher("safari; curl", "*", "*").matchesProcess(curl), true)
t("comma list", matcher("safari,curl", "*", "*").matchesProcess(curl), true)
t("trailing separator is not a wildcard", matcher("safari;", "*", "*").matchesProcess(curl), false)
t("leading separator is not a wildcard", matcher(";safari", "*", "*").matchesProcess(curl), false)
t("bundle id glob", matcher("com.google.*", "*", "*").matchesProcess(chrome), true)
t("case insensitive", matcher("CURL", "*", "*").matchesProcess(curl), true)
t("no match", matcher("firefox", "*", "*").matchesProcess(curl), false)

// ports
t("port in list", matcher("*", "*", "80,443,8000-8100").matchesPort(8050), true)
t("port exact", matcher("*", "*", "80,443").matchesPort(443), true)
t("port miss", matcher("*", "*", "80,443").matchesPort(81), false)
t("port range edge low", matcher("*", "*", "8000-8100").matchesPort(8000), true)
t("port range edge high", matcher("*", "*", "8000-8100").matchesPort(8100), true)
t("port range just out", matcher("*", "*", "8000-8100").matchesPort(8101), false)
t("all ports", matcher("*", "*", "*").matchesPort(1), true)
t("garbage port never matches", matcher("*", "*", "abc").matchesPort(1), false)
t("trailing separator in ports is not a wildcard", matcher("*", "*", "80;").matchesPort(443), false)
t("reversed range never matches", matcher("*", "*", "9000-8000").matchesPort(8500), false)

// hosts: ips, ranges, v6, domains
func dom(_ names: String...) -> [(name: String, chars: [Character])] { names.map { (name: $0, chars: Array($0)) } }
t("ip exact", matcher("*", "10.0.0.5", "*").matchesHost(ip: "10.0.0.5", domains: []), true)
t("ip wildcard octet", matcher("*", "192.168.1.*", "*").matchesHost(ip: "192.168.1.9", domains: []), true)
t("ip range", matcher("*", "10.0.0.1-10.0.0.9", "*").matchesHost(ip: "10.0.0.5", domains: []), true)
t("ip miss", matcher("*", "10.0.0.5", "*").matchesHost(ip: "10.0.0.6", domains: []), false)
t("ipv6 exact", matcher("*", "::1", "*").matchesHost(ip: "::1", domains: []), true)
t("ipv6 prefix wildcard", matcher("*", "2001:db8:*", "*").matchesHost(ip: "2001:db8::5", domains: []), true)
t("domain glob", matcher("*", "*.github.com", "*").matchesHost(ip: "1.1.1.1", domains: dom("api.github.com")), true)
t("domain glob covers the apex", matcher("*", "*.github.com", "*").matchesHost(ip: "1.1.1.1", domains: dom("github.com")), true)
t("domain miss", matcher("*", "*.gitlab.com", "*").matchesHost(ip: "1.1.1.1", domains: dom("api.github.com")), false)
t("domain exact", matcher("*", "example.com", "*").matchesHost(ip: "1.1.1.1", domains: dom("example.com")), true)
t("list of ip and domain", matcher("*", "1.2.3.4;*.github.com", "*").matchesHost(ip: "9.9.9.9", domains: dom("api.github.com")), true)
t("domain rule without any known name", matcher("*", "*.github.com", "*").matchesHost(ip: "9.9.9.9", domains: []), false)
t("all hosts", matcher("*", "*", "*").matchesHost(ip: "9.9.9.9", domains: []), true)

// The name that made the rule match.
//
// It is what the proxy that carries the traffic is told, so that the proxy can
// route the traffic by the same name the rule was matched on. A rule that
// matched by its address says nothing about a name, and a rule that names
// everything says nothing either.
ts("a rule that names a domain reports the name",
  matcher("*", "*.github.com", "*").matchHost(ip: "1.1.1.1", domains: dom("api.github.com")).byName, "api.github.com")
ts("the apex of a wildcard is the name as well",
  matcher("*", "*.github.com", "*").matchHost(ip: "1.1.1.1", domains: dom("github.com")).byName, "github.com")
ts("a rule that names an address reports no name",
  matcher("*", "10.0.0.5", "*").matchHost(ip: "10.0.0.5", domains: dom("api.github.com")).byName, nil)
ts("a rule that names everything reports no name",
  matcher("*", "*", "*").matchHost(ip: "9.9.9.9", domains: dom("api.github.com")).byName, nil)
ts("a rule that names a domain the name does not match reports no name",
  matcher("*", "*.gitlab.com", "*").matchHost(ip: "1.1.1.1", domains: dom("api.github.com")).byName, nil)
ts("a rule that matched by its address reports no name, even with a name at hand",
  matcher("*", "1.1.1.1;*.github.com", "*").matchHost(ip: "1.1.1.1", domains: dom("api.github.com")).byName, nil)
ts("the name is reported when the address does not match but the name does",
  matcher("*", "*.github.com", "*").matchHost(ip: "9.9.9.9", domains: dom("api.github.com")).byName, "api.github.com")
ts("no name at all reports no name",
  matcher("*", "*.github.com", "*").matchHost(ip: "9.9.9.9", domains: []).byName, nil)
t("the matching is the same as it was",
  matcher("*", "*.github.com", "*").matchHost(ip: "9.9.9.9", domains: dom("api.github.com")).matched, true)
t("a rule that does not match says so",
  matcher("*", "*.gitlab.com", "*").matchHost(ip: "9.9.9.9", domains: dom("api.github.com")).matched, false)

// The two pieces together: the name the rule matched is the name the proxy
// server is told.
//
// The rule that took the traffic says "*.binance.com", the answer of the dns
// proxy is eight minutes old, and the policy says the proxy server resolves
// the name. The proxy has to be given the name: a proxy that routes by name -
// Clash and its own rules, for one - cannot match a rule of its own against
// an address.
var remotePolicy = DNSPolicy()
remotePolicy.mode = .remote
let binanceRule = matcher("*", "*.binance.com", "*")
let binanceMatch = binanceRule.matchHost(ip: "108.160.170.44", domains: dom("accounts.binance.com"))
t("the name the rule matched is the name the proxy is told",
  ProxyTargetName.decide(destination: "108.160.170.44",
                         matchedByRule: binanceMatch.byName,
                         newest: (name: "accounts.binance.com", age: 845.0),
                         policy: remotePolicy,
                         sendDomain: true) == "accounts.binance.com",
  true)
t("without the name of the rule the policy still sends the name of the map",
  ProxyTargetName.decide(destination: "108.160.170.44",
                         matchedByRule: nil,
                         newest: (name: "accounts.binance.com", age: 845.0),
                         policy: remotePolicy,
                         sendDomain: true) == "accounts.binance.com",
  true)

// whether the rule names the programs it is for. it decides what the proxy
// server is told about the traffic: a rule without a program filter says that
// the traffic is ProxiRoute's own.
t("an empty program filter names no program", matcher("", "*", "*").hasProcessFilter, false)
t("a star names no program", matcher("*", "*", "*").hasProcessFilter, false)
t("a program names a program", matcher("safari", "*", "*").hasProcessFilter, true)
t("a list of programs names programs", matcher("safari; curl", "*", "*").hasProcessFilter, true)
t("a star in a list names no program", matcher("safari; *", "*", "*").hasProcessFilter, false)
t("a rule that names nothing but separators still counts as a filter", matcher(";", "*", "*").hasProcessFilter, true)

// The programs of an app, and the helpers they come with.
//
// A browser that is built on chromium or electron does not do its work in the
// program the person sees: the pages are drawn by a helper, and the helper is
// a program of its own with a name of its own. A rule that names only the
// program the person sees therefore names a program that carries no traffic
// of the pages - the traffic goes out under a name the rule does not mention,
// and it lands on the rule that catches everything.
//
// This is what the helper of Tabbit Browser is called, and what it looks
// like from the system.
let tabbit = ProxyRule.FlowProcess(bundleId: "com.tab-browser.Tabbit", processName: "Tabbit Browser")
let tabbitHelper = ProxyRule.FlowProcess(bundleId: "com.tab-browser.Tabbit.helper.renderer",
                                         processName: "Tabbit Browser Helper (Renderer)")
t("the program of the app is named by its own name", matcher("Tabbit Browser", "*", "*").matchesProcess(tabbit), true)
t("the name of the app names the helper as well", matcher("Tabbit Browser", "*", "*").matchesProcess(tabbitHelper), true)
t("a star after the name of the app names the helper", matcher("Tabbit Browser*", "*", "*").matchesProcess(tabbitHelper), true)
t("a star after the name of the app still names the app", matcher("Tabbit Browser*", "*", "*").matchesProcess(tabbit), true)
t("the bundle id of the app names the app", matcher("com.tab-browser.Tabbit", "*", "*").matchesProcess(tabbit), true)
t("the bundle id of the app names the helper as well", matcher("com.tab-browser.Tabbit", "*", "*").matchesProcess(tabbitHelper), true)
t("a star after the bundle id of the app names the helper", matcher("com.tab-browser.Tabbit*", "*", "*").matchesProcess(tabbitHelper), true)
// A name with a letter missing is not the beginning of the name of the app:
// the letter after it is a letter and not a separator, so the rule catches
// nothing. That is what keeps a rule that names "X" away from "Xcode Helper".
t("a bundle id with a letter missing names nothing", matcher("com.tab-browser.Tabbi", "*", "*").matchesProcess(tabbitHelper), false)
t("a rule that names X does not catch Xcode", matcher("X", "*", "*").matchesProcess(ProxyRule.FlowProcess(bundleId: "com.apple.dt.Xcode", processName: "Xcode Helper")), false)
t("a star is not a part of the name of the app", matcher("*Tabbit Browser*", "*", "*").matchesProcess(tabbitHelper), true)
t("the name of another program names nothing", matcher("Firefox", "*", "*").matchesProcess(tabbitHelper), false)

// The names of the other programs are read the same way, which is what makes
// a profile of Proxifier usable here: "chrome" is meant to catch every
// chrome, the way it is written there.
t("proxifier writes the name of the program", matcher("curl", "*", "*").matchesProcess(curl), true)
t("a name that is the beginning of another name catches it", matcher("Tabbit Browser Helper", "*", "*").matchesProcess(tabbitHelper), true)
t("a name that is not the beginning of another name does not", matcher("Tabbit Browser Helper (X", "*", "*").matchesProcess(tabbitHelper), false)
t("a name that differs in the middle does not", matcher("Tabbit BrowserHelper", "*", "*").matchesProcess(tabbitHelper), false)

// A rule that names a file is written with the path of that file, and the
// path is the only thing that can answer it.
let withPath = ProxyRule.FlowProcess(bundleId: "com.tab-browser.Tabbit",
                                     processName: "Tabbit Browser",
                                     path: "/Applications/Tabbit Browser.app/Contents/MacOS/Tabbit Browser")
t("a full path names the program it points at", matcher("/Applications/Tabbit Browser.app/*", "*", "*").matchesProcess(withPath), true)
t("a full path of another program names nothing", matcher("/Applications/Other.app/*", "*", "*").matchesProcess(withPath), false)
t("a star at the end of a full path names the file", matcher("/Applications/Tabbit Browser.app/Contents/MacOS/Tabbit*", "*", "*").matchesProcess(withPath), true)

print(fails == 0 ? "matcher tests: ALL PASS" : "matcher tests: \(fails) FAILED")
exit(fails == 0 ? 0 : 1)
