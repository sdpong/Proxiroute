// The family of an entry: the head that the entries of one family share.
//
// The families are what the colors of the table are built on: the entries of
// one family have one color, and the names that belong together are found at
// once.
//
// The index is built over a whole column of the table, so that a family that
// is split over two rules is one family and has one color in both of them.
//
// Compiled as main.swift by run.sh.
import Foundation

var fails = 0
func t(_ name: String, _ got: Bool, _ expected: Bool) { if got != expected { fails += 1; print("  FAIL \(name)") } else { print("  ok   \(name)") } }

func hostFamily(_ entry: String) -> String {
    return RuleEntryFamily.family(of: entry, isHost: true)
}

func programFamily(_ entry: String) -> String {
    return RuleEntryFamily.family(of: entry, isHost: false)
}

// MARK: - the family of one entry

// The two names of one network are of one family, and the networks are not.
t("the addresses of one network are of one family", hostFamily("134.96.**") == "134", true)
t("another address of the same network", hostFamily("134.109.**") == "134", true)
t("another network is a family of its own", hostFamily("10.140.**") == "10", true)
t("a third network is a family of its own", hostFamily("172.19.**") == "172", true)
t("a single address is of the network it is in", hostFamily("127.0.0.1") == "127", true)
t("an address with a wildcard is of its network", hostFamily("192.168.17.*") == "192", true)

// The name under a wildcard is the name of the family.
t("the name under a wildcard", hostFamily("*.zjtelecom.cn") == "zjtelecom", true)
t("the same name under the same wildcard", hostFamily("*.zjtelecom.com.cn") == "zjtelecom", true)
t("another domain is a family of its own", hostFamily("*.ctc.com") == "ctc", true)
t("the name itself is of the family of the wildcard", hostFamily("zjtelecom.cn") == "zjtelecom", true)

// The name of a host does not have the maker in it, the way a bundle id has.
t("a host is a family by its first name", hostFamily("github.com") == "github", true)
t("the host under the wildcard of that name", hostFamily("*.github.com") == "github", true)

// MARK: - the bundle ids and the names of the programs

// A bundle id is a family by the maker and the name.
t("a bundle id is a family by the maker", programFamily("com.tencent.qq") == "com.tencent", true)
t("another bundle id of the same maker", programFamily("com.tencent.xinWeChat") == "com.tencent", true)
t("another maker is a family of its own", programFamily("com.alibaba.DingTalkMac") == "com.alibaba", true)
t("a third maker is a family of its own", programFamily("com.metacubex.ClashX.*") == "com.metacubex", true)

// A name without dots is a family by its first word.
t("a name is a family by its first word", programFamily("App Cleaner 8") == "app", true)
t("the other name of that family", programFamily("App Cleaner Helper*") == "app", true)
t("a name of its own", programFamily("DingTalk") == "dingtalk", true)
t("a name with a space is a family by its first word", programFamily("ClashX Meta") == "clashx", true)

// The name of a program is read the same way whatever its letters are.
t("the family does not care about the letters",
  programFamily("APP CLEANER 8") == programFamily("app cleaner 8"), true)
t("the spaces around a name are not part of it", programFamily("  curl  ") == "curl", true)

// A wildcard that is the whole name has no family: it is every name.
t("a bare wildcard has no family", hostFamily("*") == "", true)
t("a bare wildcard of a program has no family", programFamily("**") == "", true)
t("an empty name has no family", hostFamily("") == "", true)

// MARK: - the families of a column

// The index is over the entries of every rule of the column.
let column = [
    ["com.tencent.qq", "DingTalk", "com.tencent.xinWeChat"],
    ["App Cleaner 8", "App Cleaner Helper*", "node"],
]
let index = RuleFamilyIndex(entries: column, isHost: false)

// The two names of one maker are of one family, and the maker is the same in
// both of the rules.
t("the family of a name in the first rule is the family of the same name in the second rule",
  index.colorIndex(of: "com.tencent.qq", isHost: false)
  == index.colorIndex(of: "com.tencent.xinWeChat", isHost: false), true)
t("the two names of one maker have a color",
  index.colorIndex(of: "com.tencent.qq", isHost: false) != nil, true)
t("the two names of the other family have a color",
  index.colorIndex(of: "App Cleaner 8", isHost: false) != nil, true)

// The two families are not the same family.
t("two families do not have the same color",
  index.colorIndex(of: "com.tencent.qq", isHost: false)
  != index.colorIndex(of: "App Cleaner 8", isHost: false), true)

// A name that is alone in its family has no color: a color of its own would
// say that it belongs to a group that is not there.
t("a name that is alone has no color", index.colorIndex(of: "DingTalk", isHost: false) == nil, true)
t("a name that is alone in the other rule has no color", index.colorIndex(of: "node", isHost: false) == nil, true)

// The same name in two rules is one family: a family that is split over two
// rules is still one family.
let split = RuleFamilyIndex(entries: [["com.tencent.qq"], ["com.tencent.xinWeChat"]], isHost: false)
t("a family that is split over two rules has a color",
  split.colorIndex(of: "com.tencent.qq", isHost: false) != nil, true)
t("the family that is split over two rules has one color",
  split.colorIndex(of: "com.tencent.qq", isHost: false)
  == split.colorIndex(of: "com.tencent.xinWeChat", isHost: false), true)

// A family of one entry in the whole column has no color.
let lonely = RuleFamilyIndex(entries: [["com.tencent.qq"], ["DingTalk"]], isHost: false)
t("a family of one entry in the whole column has no color",
  lonely.colorIndex(of: "com.tencent.qq", isHost: false) == nil, true)

// The colors are given out in the order the families are met in, so that the
// color of a family does not change from one rule to the next.
let ordered = RuleFamilyIndex(entries: [["com.tencent.qq", "com.tencent.xinWeChat"], ["App Cleaner 8", "App Cleaner Helper*"]], isHost: false)
t("the first family has the first color",
  ordered.colorIndex(of: "com.tencent.qq", isHost: false) == 0, true)
t("the second family has the second color",
  ordered.colorIndex(of: "App Cleaner 8", isHost: false) == 1, true)

// The hosts of a column are a column of their own: the same name is a family
// of the hosts and not of the programs.
let hosts = RuleFamilyIndex(entries: [["*.zjtelecom.cn", "*.zjtelecom.com.cn"]], isHost: true)
t("the two names of one host family have one color",
  hosts.colorIndex(of: "*.zjtelecom.cn", isHost: true)
  == hosts.colorIndex(of: "*.zjtelecom.com.cn", isHost: true), true)

// An empty column has no families at all.
let empty = RuleFamilyIndex(entries: [], isHost: false)
t("an empty column has no color", empty.colorIndex(of: "com.tencent.qq", isHost: false) == nil, true)

if fails > 0 {
    print("\(fails) test(s) failed")
    exit(1)
}
print("rule family tests passed")
