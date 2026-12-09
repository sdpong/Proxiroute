// The rules that name the same thing.
//
// The list marks an entry with the number of the rule that names it as well,
// so that a name that is said again in another rule - or that a wildcard of
// another rule covers - is found at once.
//
// Compiled as main.swift by run.sh.
import Foundation

var fails = 0
func t(_ name: String, _ got: Bool, _ expected: Bool) { if got != expected { fails += 1; print("  FAIL \(name)") } else { print("  ok   \(name)") } }

// The same name in two rules.
let same = RuleOverlapIndex(ruleEntries: [
    ["com.tencent.qq", "DingTalk"],
    ["com.tencent.qq", "node"],
])
t("the name that is in the other rule is marked with its number",
  same.numbers(ofEntry: 0, inRule: 0) == [2], true)
t("the same name is marked in the other rule as well",
  same.numbers(ofEntry: 0, inRule: 1) == [1], true)
t("a name that is in no other rule is not marked",
  same.numbers(ofEntry: 1, inRule: 0) == [], true)
t("a name that is in no other rule is not marked in the other rule either",
  same.numbers(ofEntry: 1, inRule: 1) == [], true)

// A name that is said twice in the same rule is not marked: the editor says
// that one is wrong, and the list has to say where the name is said again.
let twice = RuleOverlapIndex(ruleEntries: [
    ["com.tencent.qq", "com.tencent.qq"],
    ["node"],
])
t("a name that is said twice in the same rule is not marked",
  twice.numbers(ofEntry: 0, inRule: 0) == [], true)

// A wildcard of one rule that covers a name of another rule.
let covered = RuleOverlapIndex(ruleEntries: [
    ["*.tencent.com"],
    ["a.tencent.com"],
])
t("the name that the wildcard of the other rule covers is marked",
  covered.numbers(ofEntry: 0, inRule: 1) == [1], true)
t("the wildcard that covers a name of the other rule is marked",
  covered.numbers(ofEntry: 0, inRule: 0) == [2], true)

// A name that has nothing to do with the names of the other rules.
let apart = RuleOverlapIndex(ruleEntries: [
    ["com.tencent.qq"],
    ["com.alibaba.DingTalk"],
])
t("a name that is in no other rule is not marked",
  apart.numbers(ofEntry: 0, inRule: 0) == [], true)

// The number of a rule is the number it has in the list: the first rule is 1.
let three = RuleOverlapIndex(ruleEntries: [
    ["com.tencent.qq"],
    ["node"],
    ["com.tencent.qq"],
])
t("the number of the rule is the number it has in the list",
  three.numbers(ofEntry: 0, inRule: 0) == [3], true)

// The letters of a name do not change it.
let letters = RuleOverlapIndex(ruleEntries: [
    ["com.tencent.qq"],
    ["COM.TENCENT.QQ"],
])
t("the letters of a name do not change it",
  letters.numbers(ofEntry: 0, inRule: 0) == [2], true)

// Every entry of a rule has its numbers, in the order the entries are
// written.
t("the numbers of every entry of a rule are given",
  same.numbers(inRule: 0) == [[2], []], true)

// A rule that is not there has no numbers.
t("a rule that is not there has no numbers", same.numbers(inRule: 7) == [], true)
t("an entry that is not there has no numbers", same.numbers(ofEntry: 7, inRule: 0) == [], true)

if fails > 0 {
    print("\(fails) test(s) failed")
    exit(1)
}
print("rule overlap tests passed")
