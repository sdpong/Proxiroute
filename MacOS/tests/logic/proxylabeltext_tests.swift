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


// the name of a proxy in a sentence
//
// A line of the log is a sentence and not a label: the sentence says which
// proxy it is about the same way.  The id is the word that follows the name
// of the proxy, so that the id 12 is not found inside the id 125.
t("a sentence without an id is left alone",
  ProxyLabelText.resolvedIn("the connection goes out straight", labels: labels)
    == "the connection goes out straight")
t("the id in a sentence is turned back into its name",
  ProxyLabelText.resolvedIn("the connection goes through the proxy 125", labels: labels)
    == "the connection goes through SOCKS5 10.0.0.1:1080")
t("the id in the middle of a sentence is turned back too",
  ProxyLabelText.resolvedIn("the proxy 125 does not answer", labels: labels)
    == "SOCKS5 10.0.0.1:1080 does not answer")
t("two ids in a sentence are turned back one by one",
  ProxyLabelText.resolvedIn("the proxy 125 and then the proxy 126", labels: labels)
    == "SOCKS5 10.0.0.1:1080 and then HTTP 10.0.0.2:8080")
t("an id that is not in the list is left alone",
  ProxyLabelText.resolvedIn("the proxy 999 does not answer", labels: labels)
    == "the proxy 999 does not answer")
t("an id that is a part of another id is not found",
  ProxyLabelText.resolvedIn("the proxy 1256 does not answer", labels: labels)
    == "the proxy 1256 does not answer")
t("the id 12 is not found inside the id 125",
  ProxyLabelText.resolvedIn("the proxy 125", labels: ["12": "OTHER 10.0.0.3:1080"])
    == "the proxy 125")
t("a colon that ends the id stays where it was",
  ProxyLabelText.resolvedIn("the proxy 125: the server is gone", labels: labels)
    == "SOCKS5 10.0.0.1:1080: the server is gone")
t("an id that is not a number is turned back too",
  ProxyLabelText.resolvedIn("the proxy 3F2504E0-4F89 does not answer",
                            labels: ["3F2504E0-4F89": "SOCKS5 10.0.0.1:1080"])
    == "SOCKS5 10.0.0.1:1080 does not answer")

print(fails == 0 ? "proxy label text tests: ALL PASS" : "proxy label text tests: \(fails) FAILED")
exit(fails == 0 ? 0 : 1)
