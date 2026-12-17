// The name of a proxy, as the log carries it and as the window shows it.
//
// The extension writes the id of a proxy and not its address; the app turns
// the id back into the name the window has always shown.
//
// Compiled as main.swift by run.sh.
import Foundation

var fails = 0
func t(_ name: String, _ ok: Bool) { if !ok { fails += 1; print("  FAIL \(name)") } else { print("  ok   \(name)") } }

let labels = ["125": "SOCKS5 10.0.0.1:1080", "126": "HTTP 10.0.0.2:8080"]

t("a label that carries no id is left alone",
  ProxyLabelText.resolved("Direct", labels: labels) == "Direct")
t("the id of a proxy is turned back into its name",
  ProxyLabelText.resolved("the proxy 125", labels: labels) == "SOCKS5 10.0.0.1:1080")
t("a chain of two proxies is turned back name by name",
  ProxyLabelText.resolved("the proxy 125 -> the proxy 126", labels: labels)
    == "SOCKS5 10.0.0.1:1080 -> HTTP 10.0.0.2:8080")
t("an id that is not in the list is left alone",
  ProxyLabelText.resolved("the proxy 999", labels: labels) == "the proxy 999")
t("a chain with one id that is not in the list keeps the other name",
  ProxyLabelText.resolved("the proxy 125 -> the proxy 999", labels: labels)
    == "SOCKS5 10.0.0.1:1080 -> the proxy 999")
t("a label of a proxy that the log wrote itself is left alone",
  ProxyLabelText.resolved("SOCKS5 10.0.0.9:1080", labels: labels) == "SOCKS5 10.0.0.9:1080")

// the list of the names can be asked for late: the extension holds it
// behind a lock and does not want to take it when the label is a name
var asked = 0
let untouched = ProxyLabelText.resolved("Direct", names: { asked += 1; return [:] })
t("the names are not asked for when the label carries no id", asked == 0 && untouched == "Direct")
asked = 0
let askedFor = ProxyLabelText.resolved("the proxy 125", names: { asked += 1; return ["125": "SOCKS5 10.0.0.1:1080"] })
t("the names are asked for when the label carries an id", asked == 1 && askedFor == "SOCKS5 10.0.0.1:1080")
asked = 0
let unknown = ProxyLabelText.resolved("the proxy 999", names: { asked += 1; return [:] })
t("an id that is not in the list is left alone", asked == 1 && unknown == "the proxy 999")

print(fails == 0 ? "proxy label text tests: ALL PASS" : "proxy label text tests: \(fails) FAILED")
exit(fails == 0 ? 0 : 1)
