import Foundation

// What a drag does to the order of the rules, and what putting a new rule in
// does to it.
//
// The order of the list is the order the rules are read in, so these two
// functions decide what the person gets when they move a row or put a new rule
// behind another one. What is checked here is the part that is easy to get
// wrong: a rule that is dragged past itself, a drop behind the last row, a
// place that is not in the list, and a list that has changed since the drag
// began.
//
// Compiled as main.swift by run.sh.

setvbuf(stdout, nil, _IONBF, 0)

var fails = 0
func check(_ name: String, _ ok: Bool) {
    if ok {
        print("  ok   \(name)")
    } else {
        fails += 1
        print("FAIL \(name)")
    }
}

print("rule order tests:")

// a list of ids is a list of rules for these two functions: the id is all they
// look at
func moved(_ list: [String], _ id: String, _ place: Int) -> [String] {
    return RuleOrder.moved(list, id: id, toPlace: place, idOf: \.self)
}

// MARK: - a rule that is dragged

check("a rule dragged to the top is first",
      moved(["a", "b", "c"], "c", 0) == ["c", "a", "b"])

check("a rule dragged behind the first one is second",
      moved(["a", "b", "c"], "c", 1) == ["a", "c", "b"])

check("a rule dragged behind the last one is last",
      moved(["a", "b", "c"], "a", 3) == ["b", "c", "a"])

check("a rule dragged down keeps the order of the others",
      moved(["a", "b", "c", "d"], "a", 2) == ["b", "a", "c", "d"])

// a gap behind the rule that moves is one nearer once the rule is out: the
// gap between b and c is 2, and a ends up between b and c
check("a rule dragged down goes into the gap it was dropped on",
      moved(["a", "b", "c"], "a", 2) == ["b", "a", "c"])

// the gap behind a rule is the place where the rule already is
check("a rule dropped into the gap behind itself stays where it is",
      moved(["a", "b", "c"], "b", 2) == ["a", "b", "c"])

check("a rule dropped into the gap before itself stays where it is",
      moved(["a", "b", "c"], "b", 1) == ["a", "b", "c"])

check("a place that is not in the list puts the rule at the end",
      moved(["a", "b", "c"], "a", 99) == ["b", "c", "a"])

check("a place below the list puts the rule at the top",
      moved(["a", "b", "c"], "c", -5) == ["c", "a", "b"])

check("a rule that is not in the list changes nothing",
      moved(["a", "b", "c"], "z", 0) == ["a", "b", "c"])

check("an empty list stays empty",
      moved([], "a", 0) == [])

let one = moved(["a", "b", "c", "d"], "d", 1)
check("a move keeps every rule", one.count == 4 && Set(one) == Set(["a", "b", "c", "d"]))
check("a move does not repeat a rule", one.filter { $0 == "d" }.count == 1)

// MARK: - a new rule that is put in

func inserted(_ list: [String], _ item: String, _ behind: String?) -> [String]? {
    return RuleOrder.inserted(list, item: item, behind: behind, idOf: \.self)
}

check("a new rule goes behind the rule that was asked for",
      inserted(["a", "b", "c"], "n", "a") == ["a", "n", "b", "c"])

check("a new rule goes behind the last rule when the last one was asked for",
      inserted(["a", "b", "c"], "n", "c") == ["a", "b", "c", "n"])

check("a new rule goes to the end when no place was asked for",
      inserted(["a", "b", "c"], "n", nil) == ["a", "b", "c", "n"])

// a rule that was asked for and is not there any more is not the same thing as
// no rule having been asked for: nothing is put in, and the caller is told
check("nothing is put in when the rule that was asked for is gone",
      inserted(["a", "b", "c"], "n", "z") == nil)

check("a new rule is the only rule of an empty list",
      inserted([], "n", nil) == ["n"])

check("nothing is put into an empty list when a rule was asked for",
      inserted([], "n", "z") == nil)

check("putting a rule in keeps every rule that was there",
      inserted(["a", "b", "c"], "n", "b") == ["a", "b", "n", "c"])

// MARK: - the two together

// a rule that was put in behind b and is then dragged to the top
let withNew = inserted(["a", "b", "c"], "n", "b") ?? ["a", "b", "c"]
check("a rule that was put in can be dragged afterwards",
      moved(withNew, "n", 0) == ["n", "a", "b", "c"])

if fails > 0 {
    print("rule order tests: \(fails) FAIL")
    exit(1)
}
print("rule order tests: all pass")
