import Foundation

// What a drag does to the order of the rules, and what putting a new rule in
// does to it.
//
// The order of the list is the order the rules are read in. The gateway mode
// reads them from the top and the first rule that speaks about a flow decides,
// so moving a rule up or down changes what the terminals of the network get.
// This machine reads them with differences of its own: a rule that leaves the
// program, the host and the port open is only a fallback there, and for UDP a
// rule that names a program is asked before a rule that names everything. The
// place of a rule in the list is therefore not the whole story on this
// machine, which is why the window says what the number of a row is and what
// it is not.
//
// The two things a person can do to the order are kept here, away from the
// window, because they have to be right in the cases that are easy to get
// wrong: a rule that is dragged past itself, a drop after the last row, a
// place that is not in the list at all. They are plain functions of a list, so
// they can be tried without a window.
enum RuleOrder {

    /// The list with the rule of `id` put into the gap `place`.
    ///
    /// The place counts the gaps of the list as it is before the move: 0 is
    /// before the first rule, `list.count` is after the last one, and the gap
    /// after the rule at index `i` is `i + 1`. A gap that was behind the rule
    /// that moves is one gap nearer once the rule is out, and that is the only
    /// thing that has to be worked out here.
    ///
    /// The list comes back as it is when there is no rule of that id, so a
    /// drag that started from a list that has changed since does nothing.
    static func moved<T>(_ list: [T], id: String, toPlace place: Int, idOf: KeyPath<T, String>) -> [T] {
        guard let from = list.firstIndex(where: { $0[keyPath: idOf] == id }) else { return list }
        var out = list
        let item = out.remove(at: from)
        let gap = min(max(place, 0), list.count)
        let index = gap > from ? gap - 1 : gap
        out.insert(item, at: min(max(index, 0), out.count))
        return out
    }

    /// The list with `item` put right behind the rule of `id`, or `nil` when
    /// such a rule is not in the list.
    ///
    /// A rule that was asked for and is not there any more is not the same
    /// thing as no rule having been asked for: the list has changed under the
    /// person (the rules of another profile came in, the rule they pointed at
    /// was deleted), and putting the new rule at the end then would be a
    /// change nobody asked for. So the two are told apart here, and the caller
    /// decides what to say.
    ///
    /// The rule goes to the end when no rule was asked for: that is what the
    /// window did with every new rule before a place could be chosen, and it
    /// stays the answer when no place was chosen.
    static func inserted<T>(_ list: [T], item: T, behind id: String?, idOf: KeyPath<T, String>) -> [T]? {
        guard let id else { return list + [item] }
        guard let index = list.firstIndex(where: { $0[keyPath: idOf] == id }) else { return nil }
        var out = list
        out.insert(item, at: index + 1)
        return out
    }
}
