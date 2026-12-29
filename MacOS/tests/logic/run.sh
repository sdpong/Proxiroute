#!/bin/bash
# Compiles each logic test against the real extension sources and runs it. No installed extension or
# network needed, this is what could run on a hosted CI runner. Needs the Xcode command line tools.
#
# Every test of the list is run, and the summary is at the end.
#
# Before, the first test that failed stopped the whole list, and the tests
# after it were never run at all. That is how a test could stay broken for a
# day without anybody knowing: the one that broke was the fourth of the list,
# and the seventy tests behind it - among them the ones that did not even
# build any more - were never reached. A test that fails is counted and the
# others still run.
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
EXT="$HERE/../../ProxiRoute/extension"
SHARED="$HERE/../../ProxiRoute/shared"
HELPER="$HERE/../../ProxiRoute/helper"
APP="$HERE/../../ProxiRoute/ProxiRoute"
# The bridge of the dns of the app: the questions of the terminals go out over
# tls through it, and it is what the data plane asks when a question comes in.
# The tests of the data plane and of the dns of the gateway need it in their
# list of the sources - it was left out of it, so eight of them did not build
# any more. Nobody noticed, because the run stopped at the first test that
# failed, and the eight were behind it.
DNSBRIDGE="$APP/GatewayDNSBridge.swift"
# The log of the app: the bridge writes down what it does, and the file that
# holds it is needed for the same reason.
APPLOG="$APP/AppLog.swift"
# The books of the door: the values that say when a line is said and what the
# road that speaks tls cost. The bridge of the dns of the app holds the two
# classes that write them down, and these values are what they write.
DOORBOOK="$APP/GatewayDoorBook.swift"
# The state of the old network of the machine: the waking of the machine and
# the changing of the network throw it away. It is in the list of the tests
# that compile the provider, for the reason of the bridge of the dns of the
# app: a new file that is left out of a list breaks the tests that are behind
# it, and the run says that they did not build and not why.
OLDNET="$EXT/OldNetwork.swift"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
BUILT=0
NOT_BUILT=0
PASSED=0
FAILED=0



# The book of the tests.
#
# The book says how many things each test checked the last time it ran, and
# the run compares itself with it. The logic of the book is in its own file,
# so that it can be proved on its own.
BOOK="$HERE/the_book_of_the_tests.txt"
OLD_BOOK="$TMP/the_book_of_the_tests.old.txt"
NEW_BOOK="$TMP/the_book_of_the_tests.new.txt"
: > "$OLD_BOOK"
: > "$NEW_BOOK"
[ -f "$BOOK" ] && cp "$BOOK" "$OLD_BOOK"
CHECKS=0
LOST=0
MISSING=0
# The tests that check nothing at all.
ZERO=0
# How many things the tests really checked this time: the number of the lines
# they said. The book counts the places where the checks are made, and this
# is the number of the outcomes.
SAID=0

# The book of the tests, and the two functions in it.
. "$HERE/the_book.sh"

# Without a name, every test of the list is run. With a name, only that one
# is run: it is the way to try one change out without waiting for the whole
# list, and the way the book of the tests is proved on the real program.
ONLY=""
[ "$#" -gt 0 ] && ONLY="$1"

# where the scripts of the package live, for the tests that read them.
# the test files are copied into a temporary folder before they are compiled,
# so a path derived from the place of the test file would point nowhere.
export PROXIRoute_SCRIPTS="$HERE/../../ProxiRoute/scripts"
# the sources of the app, for the tests that read them.
export PROXIRoute_APP="$HERE/../../ProxiRoute/ProxiRoute"
# the sources of the helper of the gateway mode, for the tests that read them.
export PROXIRoute_HELPER="$HERE/../../ProxiRoute/helper/GatewayFilter.swift"
# the folder of the helper of the gateway mode, for the tests that read more
# than one file of it.
export PROXIRoute_HELPER_DIR="$HERE/../../ProxiRoute/helper"
# the sources of the extension, for the tests that read them.
export PROXIRoute_EXTENSION="$HERE/../../ProxiRoute/extension"
# the tools of the program, for the tests that read them.
#
# The tools are the program too: they are made of the same source and they
# wait like the rest of it does. They were not looked at until the round 66,
# and one select of them waits for ever.
export PROXIRoute_TOOLS="$HERE/../../ProxiRoute/tools"
# the sources that both of them have, for the tests that read them.
export PROXIRoute_SHARED="$HERE/../../ProxiRoute/shared"
# the tests themselves, for the test that looks for the functions that
# nobody calls: a function that only the tests call is not dead code.
export PROXIRoute_TESTS="$HERE"

run_test() {   # <test file> <extension sources...>
    local test="$1"; shift
    # Only one test was asked for: the others are not run at all, and they do
    # not go into the book either. A book that holds one test out of
    # seventy-eight would be a lie, and the next full run would think that
    # seventy-seven tests are gone.
    if [ -n "$ONLY" ] && [ "$ONLY" != "$test" ]; then
        return 0
    fi
    # The shared sources are given to every test.
    #
    # They used to be written out on every line that needed them, and a new
    # shared file broke each of those lines until it had been added to all of
    # them by hand. The shared folder is a synchronized group of both targets,
    # so every file in it is compiled into the app and into the extension, and
    # every one of them can be given to every test.
    local sources=()
    local f
    for f in "$@"; do sources+=("$f"); done
    for f in "$SHARED"/*.swift; do sources+=("$f"); done
    # the same file twice is an error for the compiler
    local unique=()
    while IFS= read -r f; do unique+=("$f"); done < <(printf '%s\n' "${sources[@]}" | awk '!seen[$0]++')
    cp "$HERE/$test" "$TMP/main.swift"
    # The map of the names is kept in a file, and every test gets a file of
    # its own.
    #
    # The tests read the file of the running program when they are not told
    # where to look, and the names the program had learned were the names of
    # the test: the test of the map of the names failed because the machine
    # was busy.
    export PROXIRoute_DNSMAP_FILE="$TMP/dnsmap-$test"
    # The file of the resolvers of the system: the app is asked where it gets
    # its resolvers, and the answer of that has to be the answer of the
    # program and not the answer of the machine the test runs on.
    #
    # The path is given before the program starts, not while it runs: a
    # variable that is given while the program runs is not seen by every
    # version of the library that reads the environment (some of them keep the
    # environment of the start), and a test that leans on that leans on the
    # machine.
    #
    # The two variables say the same thing to two readers: the first one is
    # the one the app reads, the second one is the one the test reads to find
    # out which file is its own. The test never takes its path from the first
    # one: a file that the environment points at is not the file of the test,
    # and the test does not write into it.
    export PROXIRoute_RESOLV_CONF="$TMP/resolvconf-$test"
    export PROXIRoute_RESOLV_FILE_OF_THE_TEST="$TMP/resolvconf-$test"
    # The file is made here, so that the tests that read it have something to
    # read and the file that is read belongs to this run.
    printf 'nameserver 192.168.1.1\nnameserver 192.168.2.2\n' > "$TMP/resolvconf-$test"
    if ! swiftc -o "$TMP/test" "${unique[@]}" "$TMP/main.swift" -framework NetworkExtension -framework Network 2>"$TMP/build.log"; then
        echo "BUILD FAILED for $test"
        grep -E "error:" "$TMP/build.log" | head -5 | sed 's/^/    /'
        NOT_BUILT=$((NOT_BUILT + 1))
        # the test did not run, so nothing is known about it this time: the
        # number it had is kept, so that the next run compares itself with
        # the same thing and not with a hole
        old=$(awk -v n="$test" '$1 == n { print $2 }' "$OLD_BOOK" | head -1)
        oldmark=$(awk -v n="$test" '$1 == n { print $3 }' "$OLD_BOOK" | head -1)
        echo "$test ${old:-0} ${oldmark:-none}" >> "$NEW_BOOK"
        return 0
    fi
    BUILT=$((BUILT + 1))
    # The answer of the test is kept, so that the number of the things it
    # said can be counted.
    if "$TMP/test" > "$TMP/out.txt" 2>&1; then
        PASSED=$((PASSED + 1))
    else
        echo "TEST FAILED for $test"
        FAILED=$((FAILED + 1))
    fi
    cat "$TMP/out.txt"
    # The book counts the places where the test checks something, and not the
    # lines it said.
    #
    # The lines move with the data: the test of the texts of the program says
    # a line for every text of the table of them, and the table grows and
    # shrinks with the texts. A book that counts the lines says that the test
    # lost a check when a text was taken away, and the test did not lose
    # anything. The places where the checks are made do not move like that.
    #
    # The number of the lines is kept too, and it is said at the end: it is
    # how many things the tests really checked this time.
    local checks said
    checks=$(perl "$HERE/count_the_checks.pl" "$HERE/$test")
    if [ -z "$checks" ]; then
        echo "!!! the checks of $test could not be counted"
        NOT_BUILT=$((NOT_BUILT + 1))
        old=$(awk -v n="$test" '$1 == n { print $2 }' "$OLD_BOOK" | head -1)
        oldmark=$(awk -v n="$test" '$1 == n { print $3 }' "$OLD_BOOK" | head -1)
        echo "$test ${old:-0} ${oldmark:-none}" >> "$NEW_BOOK"
        return 0
    fi
    # A test that checks nothing is a test that checks nothing.
    #
    # The book used to write a zero for such a test and nobody said anything:
    # the round 64 found thirty three tests that passed without saying one
    # word, and the book said that they checked nothing at all - which was
    # true, and nobody looked at it. A zero in the book is now said out loud
    # and it stops the run.
    if [ "$checks" = "0" ]; then
        echo "!!! $test checks nothing at all (the checks of it could not be found)"
        ZERO=$((ZERO + 1))
    fi
    said=$(grep -c "^[[:space:]]*ok[[:space:]]" "$TMP/out.txt")
    SAID=$((SAID + said))
    # The words the test said are kept as a mark of them.
    #
    # The number of the lines moves with the data: a test that says a line for
    # every text of a table says more lines when the table grows. The number
    # of the places where the checks are made does not move like that, and it
    # is the number that says that a check was lost.
    #
    # The number of the lines does not say that the check is still the same
    # one: a test can say the same number of lines and say something else
    # this time. The mark of the words is what says that: it changes when a
    # single word of a single line changes.
    #
    # It happened here: the check of the awaits of swift concurrency was
    # there, and the check said that the waits had a limit of their own. The
    # test that looks at it said the same number of lines as the round
    # before, and it was saying something else: the await was in the test
    # and not in the program.
    #
    # The way the mark is made is asked of the book, and the book writes it
    # down: two marks of two ways are not the same kind of mark, and
    # comparing them says that every test changed when none of them did.
    SAID_MARK=$(book_mark "$TMP/out.txt")
    echo "$test $checks $SAID_MARK" >> "$NEW_BOOK"
}

# a test that needs the shared sources and nothing else
run_shared_test() {   # <test file>
    local test="$1"; shift
    run_test "$test" "$@"
}

run_test matcher_tests.swift "$EXT/AppProxyProvider.swift" "$EXT/RuleHitCollector.swift" "$OLDNET" "$EXT/ProxyTargetName.swift" "$EXT/UDPRouteTable.swift" "$EXT/DNSRelayStore.swift" "$EXT/RemoteDNS.swift" "$EXT/Socks5DNSOverTCP.swift" "$EXT/Socks5UDPRelay.swift" "$EXT/DNSPolicy.swift" "$EXT/DNSQueueGate.swift" "$EXT/ChainAction.swift" "$EXT/Socks4Request.swift" "$EXT/FlowFailure.swift" "$EXT/ProviderDiagnostics.swift" "$EXT/LiveFlowRegistry.swift" "$EXT/ProxyAppIdentity.swift" "$EXT/ChainHealth.swift" "$EXT/ChainHealthProbe.swift" "$EXT/RouteOptions.swift" "$EXT/UpstreamConnection.swift" "$EXT/InterfaceWatcher.swift" "$EXT/DirectUDPSession.swift" "$EXT/TrafficDumpRuntime.swift"
run_test proxytargetname_tests.swift "$EXT/ProxyTargetName.swift" "$EXT/DNSPolicy.swift" "$APP/DNSPolicySettings.swift" "$APP/L10n.swift" 
run_test udprule_tests.swift "$EXT/AppProxyProvider.swift" "$EXT/RuleHitCollector.swift" "$OLDNET" "$EXT/ProxyTargetName.swift" "$EXT/UDPRouteTable.swift" "$EXT/DNSRelayStore.swift" "$EXT/RemoteDNS.swift" "$EXT/Socks5DNSOverTCP.swift" "$EXT/Socks5UDPRelay.swift" "$EXT/DNSPolicy.swift" "$EXT/DNSQueueGate.swift" "$EXT/ChainAction.swift" "$EXT/Socks4Request.swift" "$EXT/FlowFailure.swift" "$EXT/ProviderDiagnostics.swift" "$EXT/LiveFlowRegistry.swift" "$EXT/ProxyAppIdentity.swift" "$EXT/ChainHealth.swift" "$EXT/ChainHealthProbe.swift" "$EXT/RouteOptions.swift" "$EXT/UpstreamConnection.swift" "$EXT/InterfaceWatcher.swift" "$EXT/DirectUDPSession.swift" "$EXT/TrafficDumpRuntime.swift"
run_test dnsremote_tests.swift "$EXT/AppProxyProvider.swift" "$EXT/RuleHitCollector.swift" "$OLDNET" "$EXT/ProxyTargetName.swift" "$EXT/UDPRouteTable.swift" "$EXT/DNSRelayStore.swift" "$EXT/RemoteDNS.swift" "$EXT/Socks5DNSOverTCP.swift" "$EXT/Socks5UDPRelay.swift" "$EXT/DNSPolicy.swift" "$EXT/DNSQueueGate.swift" "$EXT/ChainAction.swift" "$EXT/Socks4Request.swift" "$EXT/FlowFailure.swift" "$EXT/ProviderDiagnostics.swift" "$EXT/LiveFlowRegistry.swift" "$EXT/ProxyAppIdentity.swift" "$EXT/ChainHealth.swift" "$EXT/ChainHealthProbe.swift" "$EXT/RouteOptions.swift" "$EXT/UpstreamConnection.swift" "$EXT/InterfaceWatcher.swift" "$EXT/DirectUDPSession.swift" "$EXT/TrafficDumpRuntime.swift"
# The book of the pairs: the pairs of a tunnel and a resolver are counted one
# by one, and the pairs are asked two at a time, the ones that answer first.
run_test dnspairbook_tests.swift "$EXT/AppProxyProvider.swift" "$EXT/RuleHitCollector.swift" "$OLDNET" "$EXT/ProxyTargetName.swift" "$EXT/UDPRouteTable.swift" "$EXT/DNSRelayStore.swift" "$EXT/RemoteDNS.swift" "$EXT/Socks5DNSOverTCP.swift" "$EXT/Socks5UDPRelay.swift" "$EXT/DNSPolicy.swift" "$EXT/DNSQueueGate.swift" "$EXT/ChainAction.swift" "$EXT/Socks4Request.swift" "$EXT/FlowFailure.swift" "$EXT/ProviderDiagnostics.swift" "$EXT/LiveFlowRegistry.swift" "$EXT/ProxyAppIdentity.swift" "$EXT/ChainHealth.swift" "$EXT/ChainHealthProbe.swift" "$EXT/RouteOptions.swift" "$EXT/UpstreamConnection.swift" "$EXT/InterfaceWatcher.swift" "$EXT/DirectUDPSession.swift" "$EXT/TrafficDumpRuntime.swift"
run_shared_test dnsmap_tests.swift
# The rules that were changed in the window: the list has to reach the
# extension, and the answer of the extension says whether it did. When it does
# not, the tunnel is restarted and the rules go in with the start of it.
run_test rulesync_tests.swift "$APP/RuleSyncBook.swift" "$APP/TunnelRestartPlan.swift" "$APP/RuleSyncDelivery.swift" "$APP/RuleSyncDecision.swift" "$APP/OneTime.swift" "$APP/ManualStop.swift" "$APP/RuleChunks.swift"
# The silence of the provider channel: what the handshakes have seen since the
# app started decides whether the rule sync messages are held back. The count
# and the threshold are asked about here without a tunnel, and the places in
# the app that ask them are looked at in the source.
run_test channelsilence_tests.swift "$APP/ProviderChannelSilence.swift"
run_test ruletableverdict_tests.swift "$APP/RuleTableVerdict.swift"
run_test rulechunks_tests.swift "$APP/RuleChunks.swift"
# The order of the rules: what a drag does to the list, and where a new rule
# goes when it is put behind another one. The window asks these two, and the
# list that is written into the preferences is what they give back.
run_test ruleorder_tests.swift "$APP/RuleOrder.swift"
# The generations of the list of the rules, whether a change that began in one
# of them may still be written, and what became of a list that was given to
# the gateway. The places of the window and of the view model that use them
# are looked at in the sources.
run_test rulelistclaim_tests.swift "$APP/RuleListClaim.swift" "$APP/GatewayRulesChange.swift"
run_test dnsprobe_tests.swift "$APP/DNSFallbackBook.swift" "$APP/DNSProxyProbe.swift"
# The names the app asks the proxy about itself: the shape of them is written
# down in one place, and the extension keeps them out of its log. Every line
# of the extension that writes about a name has to give the name to the gate.
run_test ownquestions_tests.swift "$EXT/ProviderDiagnostics.swift"
# The five levels of the log, and the gate that lets the lines through: the
# level first, then the name of the app's own question, then the table of
# the lines that were said.
run_test loglevel_tests.swift "$EXT/ProviderDiagnostics.swift"
run_test dnsfallback_tests.swift "$APP/DNSFallbackBook.swift" "$APP/DNSProxyProbe.swift" "$SHARED/DNSRoadBook.swift"

# The answer of the machine itself, for the time when the road of the other
# side of the world is dark: the extension asks a resolver that the policy
# names, in plain text, and answers the program with what it says.
run_test dnsnetworkfallback_tests.swift "$EXT/DNSNetworkFallback.swift"
run_test dnsfallbacktiming_tests.swift "$EXT/DNSNetworkFallback.swift" "$EXT/DNSFallbackTiming.swift"

# The clock of the roads: the moment the two roads are dark together, every
# answer that comes in, and the moment the machine answers the program
# itself, all of them on one clock.
run_test dnsroadclock_tests.swift "$EXT/DNSNetworkFallback.swift"

run_test dnsprovideranswerplan_tests.swift "$EXT/DNSProviderAnswerPlan.swift"
run_test dnsqueuegate_tests.swift "$EXT/DNSQueueGate.swift"
run_test dnsprovidercompiles_tests.swift "$EXT/DNSProxyProvider.swift" "$EXT/RemoteDNS.swift" "$EXT/Socks5UDPRelay.swift" "$EXT/Socks5DNSOverTCP.swift" "$EXT/DNSPolicy.swift" "$EXT/DNSQueueGate.swift" "$EXT/DNSStatusWriter.swift" "$EXT/DNSNetworkFallback.swift" "$EXT/DNSRelayStore.swift" "$EXT/ProviderDiagnostics.swift" "$EXT/DNSProviderAnswerPlan.swift" "$EXT/DNSFallbackTiming.swift" "$EXT/AppProxyProvider.swift" "$EXT/RuleHitCollector.swift" "$OLDNET" "$EXT/ProxyTargetName.swift" "$EXT/UDPRouteTable.swift" "$EXT/ChainAction.swift" "$EXT/Socks4Request.swift" "$EXT/FlowFailure.swift" "$EXT/LiveFlowRegistry.swift" "$EXT/ProxyAppIdentity.swift" "$EXT/ChainHealth.swift" "$EXT/ChainHealthProbe.swift" "$EXT/RouteOptions.swift" "$EXT/UpstreamConnection.swift" "$EXT/InterfaceWatcher.swift" "$EXT/DirectUDPSession.swift" "$EXT/TrafficDumpRuntime.swift"
run_test dnsfirstanswer_tests.swift "$APP/DNSFirstAnswerWatch.swift" "$APP/DNSFallbackBook.swift" "$APP/DNSTheDarksOfTheMachine.swift" "$APP/DNSProxyProbe.swift"
run_test dnsproviderbook_tests.swift "$APP/DNSProviderBook.swift" "$APP/NetworkConfigOwner.swift"
run_test dnsthedarksofthemachine_tests.swift "$APP/DNSTheDarksOfTheMachine.swift" "$APP/DNSProviderBook.swift" "$APP/DNSFallbackBook.swift"
# The answer of the machine that comes back late: the entry of the dns proxy
# can be written while the question is on its way, and an answer about the
# entry as it was before that write must not decide what the entry is now.
run_test dnsstaleness_tests.swift "$APP/DNSTheAnswerOfTheMachine.swift" "$APP/DNSEntryState.swift"
# The road over tcp has to remember that a pair failed: the road over udp has
# had that since the beginning and the road over tcp did not, so the same dead
# proxy was asked over tcp seven hundred and twelve times in sixty one
# milliseconds.
run_test dnstcpbook_tests.swift "$EXT/Socks5DNSOverTCP.swift" "$EXT/Socks5UDPRelay.swift" "$EXT/RemoteDNS.swift" "$EXT/ProviderDiagnostics.swift" "$EXT/DNSPolicy.swift" "$EXT/DNSQueueGate.swift" "$EXT/DNSRelayStore.swift"
run_test dnsrelaylabel_tests.swift "$EXT/Socks5DNSOverTCP.swift" "$EXT/Socks5UDPRelay.swift" "$EXT/RemoteDNS.swift" "$EXT/ProviderDiagnostics.swift" "$EXT/DNSPolicy.swift" "$EXT/DNSQueueGate.swift" "$EXT/DNSRelayStore.swift"
# The verdict of the book of the provider: the two branches of it have to ask
# for the same number, and the head of the book says two.
run_test dnsproviderverdict_tests.swift "$APP/DNSProviderBook.swift" "$APP/NetworkConfigOwner.swift"
# The answer of the provider breaks the row of the silences: the row was not a
# row of silences in a row, and the silence that comes back late was counted
# over an answer that had already broken it. Both were measured on the machine
# on the second of December 2026.
run_test dnsprovideranswered_tests.swift "$APP/DNSProviderBook.swift"
# The road of the other side of the world is dark: the names of the machine
# must not go out in plain text, and the shape of that way out is in the code.
run_test dnsdarknesswindow_tests.swift "$EXT/DNSNetworkFallback.swift"
# The way out of the hold of the provider book: the entry is written on again
# from time to time, and the system is asked whether the provider answers.
# The log of the app is in the list of the sources: the revival says in it
# what the system answered when it would not read or write the entry.
run_test dnsproviderrevival_tests.swift "$APP/DNSProviderRevival.swift" "$APP/AppLog.swift"
# The resolvers of the card of the machine: the ipv6 resolver is taken away
# while the entry of the dns proxy is on, because the questions that go to it
# would go out in plain text.
run_test dnsresolvers_tests.swift "$HELPER/DNSResolvers.swift" "$APP/ToolRunner.swift" "$APP/GatewayProtocol.swift" "$APP/DNSResolverState.swift" "$APP/L10n.swift" "$APP/GatewayHelperClient.swift"
run_test dnsexit_tests.swift "$APP/DNSExitBook.swift" "$APP/AppLog.swift" "$APP/CLIArguments.swift" "$APP/NetworkConfigOwner.swift" "$APP/UpstreamWait.swift" "$APP/ToolRunner.swift" "$APP/InstanceLock.swift" "$APP/NetworkReadiness.swift" "$APP/LaunchOrigin.swift"
run_test dnsroadprobe_tests.swift "$APP/ExtensionRoadState.swift"
run_test dnsroad_tests.swift
run_test dnsroad_tls_tests.swift
run_test dnsovertlskept_tests.swift
run_test dnsplaces_tests.swift
# The answer to the question of the entry of the dns proxy: whether it has to
# be written on or written off. The answer used to be worked out before the
# entry was read, and the write that followed it landed with an answer that
# was already old. The answer is worked out at the moment of the write now.
run_test dnsentrydecision_tests.swift "$APP/DNSEntryDecision.swift"
# One write of the entry of the dns proxy at a time: the rule is a type of
# its own, and the app takes it before the reading of the entry.
run_test entrywritegate_tests.swift "$APP/EntryWriteGate.swift"
# The answer of the system about the entry of the dns proxy, and the claim of
# the write of it: the two halves of one write take the claim, and one of
# them writes the entry.
run_test dnsanswer_tests.swift "$APP/DNSAnswer.swift"
# The half that waits for the answer of the system, when it comes late: it
# keeps its say, it looks at the entry again, and the write that comes after
# the one that was made without asking takes the gate of the write again.
run_test dnslatesay_tests.swift "$APP/DNSAnswer.swift"
# The probe of the provider, while the entry of the dns proxy is off: the
# system does not call the provider then, so the question is not asked and
# its silence is not a silence. The machine is asked all the same, and the
# hold of the book still opens when the machine has no name.
run_test probeoff_tests.swift "$APP/DNSFallbackBook.swift" "$APP/DNSTheDarksOfTheMachine.swift" "$APP/DNSProviderBook.swift" "$APP/DNSProxyProbe.swift"
# The state of the entry of the dns proxy, and the number of the writes that
# landed: the half that comes late has to know whether the state it has is
# the newest one.
run_test entrystate_tests.swift "$APP/DNSEntryState.swift"
# The step that is turned off and turned on again: the half that was refused
# is not the whole step, and the whole step is not a success because of the
# half that was taken.
run_test halfrefused_tests.swift "$APP/DNSProviderRevival.swift" "$APP/AppLog.swift"
# The way to install the helper of the gateway mode: it is not a door of the
# gateway mode only, and the rule that says when it is offered is a rule of
# its own.
run_test helperoffer_tests.swift "$APP/HelperOffer.swift" "$APP/DNSResolverState.swift" "$APP/RuntimeMode.swift" "$APP/L10n.swift" "$APP/GatewayProtocol.swift"
# The clock of the chance that the provider is given: the chance is the only
# way out of the hold of the book of the provider, and a new hold starts the
# clock over instead of waiting for the time that was left of the interval
# of the last chance of the hold before it.
run_test providerchance_tests.swift "$APP/DNSProviderChance.swift" "$APP/DNSProviderRevival.swift" "$APP/AppLog.swift"
# The gate of the tunnel: while the tunnel is down the entry of the dns proxy
# is not written on and the provider is not given a chance, and the first
# chance after the tunnel comes back is due at once.
run_test tunneldown_tests.swift "$APP/DNSWhenTheTunnelIsDown.swift" "$APP/DNSProviderChance.swift" "$APP/DNSProviderRevival.swift" "$APP/AppLog.swift"
run_shared_test ipv6_tests.swift
run_test dnspolicy_tests.swift "$EXT/DNSPolicy.swift" "$APP/DNSPolicySettings.swift" "$APP/L10n.swift" 
run_shared_test dnsparser_tests.swift
# The answer of the road of the other side of the world, and the question of
# whether it answered at all.
#
# The road answers in a hundred and fifty milliseconds, and the answer was
# thrown away when it carried no address - so the answer of the resolver of
# this Mac was written back over it. This test holds the two apart: the
# message that came back is the answer, whatever it holds in it.
run_shared_test dnsremoteanswer_tests.swift
run_shared_test dnscache_tests.swift
run_shared_test upstreamhealth_tests.swift
run_test activitylogsink_tests.swift "$APP/ActivityLogSink.swift"
run_test applog_tests.swift "$APP/AppLog.swift"
# The four moments of one write of the entry of the dns proxy: the time of
# the system and the time of the app are two numbers and not one, and the
# line of the log says them apart.
run_test writetiming_tests.swift "$APP/AppLog.swift"
# The witness of a refusal and the witness of a removal: the domain and the
# code of every refusal of the system, and a line that says that the entry of
# the dns proxy was taken out of the system.
run_test refusalwitness_tests.swift "$APP/AppLog.swift"
# The reading of the answer of the machine, and the reason in it: the dark has
# more than one cause, and the app said the same words for all of them.
run_test darknesswitness_tests.swift "$APP/DNSFallbackBook.swift" "$APP/DNSTheDarksOfTheMachine.swift" "$APP/DNSProxyProbe.swift" "$APP/AppLog.swift"
run_test socks5relay_tests.swift "$EXT/Socks5UDPRelay.swift" "$EXT/ProviderDiagnostics.swift"
run_test socks5dns_tests.swift "$EXT/Socks5DNSOverTCP.swift" "$EXT/Socks5UDPRelay.swift" "$EXT/RemoteDNS.swift" "$EXT/Socks5DNSOverTCP.swift" "$EXT/ProviderDiagnostics.swift" "$EXT/DNSPolicy.swift" "$EXT/DNSQueueGate.swift" "$EXT/DNSRelayStore.swift"
run_test udp_routes_tests.swift "$EXT/UDPRouteTable.swift"
run_test dnsrelaystore_tests.swift "$EXT/DNSRelayStore.swift" "$EXT/Socks5UDPRelay.swift" "$EXT/ProviderDiagnostics.swift"
run_shared_test relayselection_tests.swift
run_test dnsstatus_tests.swift "$EXT/DNSStatusWriter.swift" "$APP/DNSStatusLine.swift" "$APP/ExtensionLogReader.swift" "$APP/ToolRunner.swift" "$APP/L10n.swift"
run_test flowfailure_tests.swift "$EXT/FlowFailure.swift"
run_test diagnostics_tests.swift "$EXT/ProviderDiagnostics.swift"
run_test liveflow_tests.swift "$EXT/LiveFlowRegistry.swift"
run_test liveflowrows_tests.swift "$APP/LiveFlowRows.swift"
run_test cli_tests.swift "$APP/CLIArguments.swift" "$APP/CLIProfile.swift" "$APP/CLIText.swift" "$APP/PPXImporter.swift" "$APP/ProxyChain.swift" "$APP/ProxyConfig.swift" "$APP/CredentialStore.swift" "$APP/ProfileExchange.swift" "$APP/L10n.swift" "$APP/RouteSettings.swift" "$APP/ProxyTLS.swift" "$APP/ProxyAuth.swift"
run_test processlist_tests.swift "$APP/ProcessList.swift"
run_test chain_tests.swift "$EXT/ChainAction.swift" "$APP/ProxyChain.swift" "$APP/L10n.swift"
run_test chainstorage_tests.swift "$APP/ProxyChain.swift" "$APP/L10n.swift"
run_test ppx_tests.swift "$APP/PPXImporter.swift" "$APP/ProxyChain.swift" "$APP/L10n.swift"
run_test socks4_tests.swift "$EXT/Socks4Request.swift"
run_test handshake_tests.swift "$APP/ExtensionHandshake.swift" "$EXT/AppProxyProvider.swift" "$EXT/RuleHitCollector.swift" "$OLDNET" "$EXT/ProxyTargetName.swift" "$EXT/UDPRouteTable.swift" "$EXT/DNSRelayStore.swift" "$EXT/RemoteDNS.swift" "$EXT/Socks5DNSOverTCP.swift" "$EXT/Socks5UDPRelay.swift" "$EXT/DNSPolicy.swift" "$EXT/DNSQueueGate.swift" "$EXT/ChainAction.swift" "$EXT/Socks4Request.swift" "$EXT/FlowFailure.swift" "$EXT/ProviderDiagnostics.swift" "$EXT/LiveFlowRegistry.swift" "$EXT/ProxyAppIdentity.swift" "$EXT/ChainHealth.swift" "$EXT/ChainHealthProbe.swift" "$EXT/RouteOptions.swift" "$EXT/UpstreamConnection.swift" "$EXT/InterfaceWatcher.swift" "$EXT/DirectUDPSession.swift" "$EXT/TrafficDumpRuntime.swift"
run_test extensionlog_tests.swift "$APP/ExtensionLogReader.swift" "$APP/ToolRunner.swift" "$APP/L10n.swift"
run_test configurationremoved_tests.swift "$APP/ExtensionLogReader.swift" "$APP/ToolRunner.swift" "$APP/L10n.swift"
run_test rulepattern_tests.swift "$APP/RulePatternValidator.swift"
# The speed of the check of the list of the names of a rule, and the fact that
# it says the same things as the slow way said: the editor of the rules was
# not usable while the list of the names was read again for every pair.
run_test rulepatternspeed_tests.swift "$APP/RulePatternValidator.swift" "$APP/RuleNameIndex.swift"
# The family of an entry: the head that the entries of one family share, and
# the colors of the table are built on it.
run_test rulefamily_tests.swift "$APP/RuleEntryFamily.swift"
run_test ruleoverlap_tests.swift "$APP/RuleOverlapIndex.swift" "$APP/RulePatternValidator.swift"
run_test ruleusage_tests.swift "$APP/RuleProgramUsage.swift" "$APP/RuleNameIndex.swift" "$APP/RulePatternValidator.swift" "$APP/ProcessList.swift"
run_test appid_tests.swift "$EXT/ProxyAppIdentity.swift"
run_test chainhealth_tests.swift "$EXT/ChainHealth.swift"
# The name of a proxy, as the log carries it and as the window shows it: the
# extension writes the id of a proxy and the app turns it back into a name.
run_test proxylabeltext_tests.swift
# The lines of the extension that name a proxy of a chain: they say which
# proxy it is by its id and not by its address.
run_test chainlabel_tests.swift
# The key of the health of a hop: the extension does not write the address of
# a remote proxy down, so the app keys the health by the id of the proxy.
run_test chainhealthkey_tests.swift
# The name of a proxy in the messages of the provider channel: the extension
# turns the id back into the name when it answers, because those messages are
# shown in the window and in the terminal.
run_test channelproxyname_tests.swift
# The lines of the extension that name a proxy: they say which proxy it is by
# its id, and the address of a proxy is not written down any more.
run_test proxyidlabel_tests.swift
# The lines of the gateway that say which way out a connection went: they say
# the id of the proxy, and the window of the app puts the name back.
run_test gatewayproxyname_tests.swift
run_test l10n_tests.swift "$APP/L10n.swift"
run_test route_tests.swift "$EXT/RouteOptions.swift"
run_shared_test localaddress_tests.swift
run_test proxyhandshake_tests.swift "$APP/LocalProxyUpstream.swift" "$APP/LocalProxySocket.swift" "$APP/ProxyRuleEngine.swift" "$APP/ProxyTLS.swift" "$APP/ProxyAuth.swift"
run_test localproxy_tests.swift "$APP/LocalProxyServer.swift" "$APP/WLocProtocol.swift" "$APP/WLocResponseBuilder.swift" "$APP/WLocPACPortal.swift" "$APP/WLocHTTPSProxy.swift" "$APP/LocalProxySocket.swift" "$APP/LocalProxyUpstream.swift" "$APP/LocalProxyUDPRelay.swift" "$APP/UDPRelayClients.swift" "$APP/LocalProxySettings.swift" "$APP/LocalProxyAccess.swift" "$APP/CredentialStore.swift" "$APP/ProxyConfig.swift" "$APP/LocalAddresses.swift" "$APP/ToolRunner.swift" "$APP/ProxyRuleEngine.swift" "$APP/ProxyTLS.swift" "$APP/ProxyAuth.swift" "$APP/WfcSettings.swift" "$APP/WfcUDPForwarder.swift"
run_test ruleengine_tests.swift "$APP/ProxyRuleEngine.swift"
run_test rule_agreement_tests.swift "$APP/ProxyRuleEngine.swift" "$APP/EngineRulesFromPreferences.swift" "$EXT/AppProxyProvider.swift" "$EXT/RuleHitCollector.swift" "$OLDNET" "$EXT/ProxyTargetName.swift" "$EXT/UDPRouteTable.swift" "$EXT/DNSRelayStore.swift" "$EXT/RemoteDNS.swift" "$EXT/Socks5DNSOverTCP.swift" "$EXT/Socks5UDPRelay.swift" "$EXT/DNSPolicy.swift" "$EXT/DNSQueueGate.swift" "$EXT/ChainAction.swift" "$EXT/Socks4Request.swift" "$EXT/FlowFailure.swift" "$EXT/ProviderDiagnostics.swift" "$EXT/LiveFlowRegistry.swift" "$EXT/ProxyAppIdentity.swift" "$EXT/ChainHealth.swift" "$EXT/ChainHealthProbe.swift" "$EXT/RouteOptions.swift" "$EXT/UpstreamConnection.swift" "$EXT/InterfaceWatcher.swift" "$EXT/DirectUDPSession.swift" "$EXT/TrafficDumpRuntime.swift"
run_test runtimemode_tests.swift "$APP/RuntimeMode.swift"
run_test trafficmerge_tests.swift "$APP/TrafficMerge.swift"
run_test gatewayfilter_tests.swift "$APP/GatewayProtocol.swift" "$HELPER/GatewayFilter.swift" "$HELPER/GatewayAnchor.swift" "$APP/ToolRunner.swift" "$HELPER/GatewayNetwork.swift" "$HELPER/GatewayEnablePlan.swift"
run_test gateway_tests.swift "$APP/GatewayProtocol.swift" "$HELPER/GatewayFilter.swift" "$HELPER/GatewayAnchor.swift" "$APP/ToolRunner.swift" "$HELPER/GatewayNetwork.swift" "$HELPER/GatewayEnablePlan.swift"
run_test gateway_anchor_tests.swift "$APP/GatewayProtocol.swift" "$HELPER/GatewayFilter.swift" "$HELPER/GatewayAnchor.swift" "$APP/ToolRunner.swift" "$HELPER/GatewayNetwork.swift" "$HELPER/GatewayEnablePlan.swift"
run_test gateway_address_tests.swift "$APP/GatewayAddressMover.swift"
run_test gateway_ruleskeeper_tests.swift "$HELPER/GatewayRulesKeeper.swift"
run_test gateway_rulesplan_tests.swift "$HELPER/GatewayRulesPlan.swift"
run_test gateway_sigpipe_tests.swift
run_test gateway_filterorder_tests.swift
run_test gateway_enableplan_tests.swift "$HELPER/GatewayEnablePlan.swift"
run_test gateway_putback_tests.swift "$APP/GatewayProtocol.swift" "$HELPER/GatewayFilter.swift" "$HELPER/GatewayAnchor.swift" "$APP/ToolRunner.swift" "$HELPER/GatewayNetwork.swift" "$HELPER/GatewayEnablePlan.swift"
run_test gateway_socketguard_tests.swift "$APP/GatewayProtocol.swift"
run_test gateway_pfwatch_tests.swift "$HELPER/GatewayPfWatch.swift" "$APP/ToolRunner.swift"
run_test gateway_pffiles_tests.swift "$HELPER/GatewayPfWatch.swift" "$HELPER/GatewayPfFiles.swift" "$HELPER/GatewayAnchor.swift" "$APP/ToolRunner.swift"
run_test gateway_dataplane_tests.swift "$APP/GatewayDataPlane.swift" "$APP/GatewayAccessPolicyStore.swift" "$APP/GatewayClientPolicy.swift" "$APP/GatewayTableIdentity.swift" "$APP/GatewayDNSChannel.swift" "$APP/DNSPolicySettings.swift" "$APP/L10n.swift" "$APP/GatewayUDPSession.swift" "$APP/GatewayProtocol.swift" "$APP/GatewayHelperClient.swift" "$APP/ProxyRuleEngine.swift" "$APP/LocalProxySocket.swift" "$APP/LocalProxyUpstream.swift" "$APP/GatewayRouting.swift" "$APP/RouteSettings.swift" "$APP/GatewayDNS.swift" "$APP/LocalAddresses.swift" "$DNSBRIDGE" "$DOORBOOK" "$APPLOG" "$APP/ProxyTLS.swift" "$APP/ProxyAuth.swift"
run_test gateway_hotrules_tests.swift "$APP/GatewayDataPlane.swift" "$APP/GatewayAccessPolicyStore.swift" "$APP/GatewayClientPolicy.swift" "$APP/GatewayTableIdentity.swift" "$APP/GatewayDNSChannel.swift" "$APP/DNSPolicySettings.swift" "$APP/L10n.swift" "$APP/GatewayUDPSession.swift" "$APP/GatewayProtocol.swift" "$APP/GatewayHelperClient.swift" "$APP/ProxyRuleEngine.swift" "$APP/LocalProxySocket.swift" "$APP/LocalProxyUpstream.swift" "$APP/GatewayRouting.swift" "$APP/RouteSettings.swift" "$APP/GatewayDNS.swift" "$APP/LocalAddresses.swift" "$DNSBRIDGE" "$DOORBOOK" "$APPLOG" "$APP/ProxyTLS.swift" "$APP/ProxyAuth.swift"
run_test gateway_routing_tests.swift "$APP/GatewayRouting.swift" "$APP/GatewayDataPlane.swift" "$APP/GatewayAccessPolicyStore.swift" "$APP/GatewayClientPolicy.swift" "$APP/GatewayTableIdentity.swift" "$APP/GatewayDNSChannel.swift" "$APP/DNSPolicySettings.swift" "$APP/L10n.swift" "$APP/GatewayUDPSession.swift" "$APP/GatewayProtocol.swift" "$APP/GatewayHelperClient.swift" "$APP/ProxyRuleEngine.swift" "$APP/EngineRulesFromPreferences.swift" "$APP/LocalProxySocket.swift" "$APP/LocalProxyUpstream.swift" "$APP/RouteSettings.swift" "$APP/GatewayDNS.swift" "$APP/LocalAddresses.swift" "$DNSBRIDGE" "$DOORBOOK" "$APPLOG" "$APP/ProxyTLS.swift" "$APP/ProxyAuth.swift"
run_test gateway_coverage_tests.swift "$APP/GatewayCoverage.swift" "$APP/ProxyRuleEngine.swift" "$APP/L10n.swift"
run_test gateway_dns_tests.swift "$APP/GatewayDNS.swift" "$APP/GatewayDataPlane.swift" "$APP/GatewayAccessPolicyStore.swift" "$APP/GatewayClientPolicy.swift" "$APP/GatewayTableIdentity.swift" "$APP/GatewayDNSChannel.swift" "$APP/DNSPolicySettings.swift" "$APP/L10n.swift" "$APP/GatewayUDPSession.swift" "$APP/GatewayProtocol.swift" "$APP/GatewayHelperClient.swift" "$APP/ProxyRuleEngine.swift" "$APP/LocalProxySocket.swift" "$APP/LocalProxyUpstream.swift" "$APP/GatewayRouting.swift" "$APP/RouteSettings.swift" "$APP/LocalAddresses.swift" "$DNSBRIDGE" "$DOORBOOK" "$APPLOG" "$APP/ProxyTLS.swift" "$APP/ProxyAuth.swift"
run_test gateway_dns_flow_tests.swift "$APP/GatewayDNS.swift" "$APP/GatewayDataPlane.swift" "$APP/GatewayAccessPolicyStore.swift" "$APP/GatewayClientPolicy.swift" "$APP/GatewayTableIdentity.swift" "$APP/GatewayDNSChannel.swift" "$APP/DNSPolicySettings.swift" "$APP/L10n.swift" "$APP/GatewayUDPSession.swift" "$APP/GatewayProtocol.swift" "$APP/GatewayHelperClient.swift" "$APP/ProxyRuleEngine.swift" "$APP/LocalProxySocket.swift" "$APP/LocalProxyUpstream.swift" "$APP/GatewayRouting.swift" "$APP/RouteSettings.swift" "$APP/LocalAddresses.swift" "$DNSBRIDGE" "$DOORBOOK" "$APPLOG" "$APP/ProxyTLS.swift" "$APP/ProxyAuth.swift"
run_test gateway_dnschannel_tests.swift "$APP/GatewayDataPlane.swift" "$APP/GatewayAccessPolicyStore.swift" "$APP/GatewayClientPolicy.swift" "$APP/GatewayTableIdentity.swift" "$APP/GatewayDNSChannel.swift" "$APP/DNSPolicySettings.swift" "$APP/L10n.swift" "$APP/GatewayUDPSession.swift" "$APP/GatewayProtocol.swift" "$APP/GatewayHelperClient.swift" "$APP/ProxyRuleEngine.swift" "$APP/LocalProxySocket.swift" "$APP/LocalProxyUpstream.swift" "$APP/GatewayRouting.swift" "$APP/RouteSettings.swift" "$APP/GatewayDNS.swift" "$APP/LocalAddresses.swift" "$DNSBRIDGE" "$DOORBOOK" "$APPLOG" "$APP/ProxyTLS.swift" "$APP/ProxyAuth.swift"
run_test gateway_dnsresolver_tests.swift "$APP/GatewayDNSChannel.swift" "$APP/GatewayHelperClient.swift" "$APP/DNSPolicySettings.swift" "$APP/L10n.swift" "$APP/GatewayDNS.swift" "$APP/LocalProxySocket.swift" "$APP/LocalProxyUpstream.swift" "$APP/ProxyRuleEngine.swift" "$APP/GatewayUDPSession.swift" "$APP/GatewayProtocol.swift" "$APP/GatewayHelperClient.swift" "$APP/GatewayRouting.swift" "$APP/RouteSettings.swift" "$APP/GatewayDataPlane.swift" "$APP/GatewayAccessPolicyStore.swift" "$APP/GatewayClientPolicy.swift" "$APP/GatewayTableIdentity.swift" "$APP/LocalAddresses.swift" "$DNSBRIDGE" "$DOORBOOK" "$APPLOG" "$APP/ProxyTLS.swift" "$APP/ProxyAuth.swift"
run_shared_test gateway_fakedns_tests.swift
run_test gateway_traffic_tests.swift "$APP/GatewayDataPlane.swift" "$APP/GatewayAccessPolicyStore.swift" "$APP/GatewayClientPolicy.swift" "$APP/GatewayTableIdentity.swift" "$APP/GatewayDNSChannel.swift" "$APP/DNSPolicySettings.swift" "$APP/L10n.swift" "$APP/GatewayUDPSession.swift" "$APP/GatewayProtocol.swift" "$APP/GatewayHelperClient.swift" "$APP/ProxyRuleEngine.swift" "$APP/LocalProxySocket.swift" "$APP/LocalProxyUpstream.swift" "$APP/GatewayRouting.swift" "$APP/RouteSettings.swift" "$APP/GatewayDNS.swift" "$APP/LocalAddresses.swift" "$DNSBRIDGE" "$DOORBOOK" "$APPLOG" "$APP/ProxyTLS.swift" "$APP/ProxyAuth.swift"
run_test gateway_flowrows_tests.swift "$APP/GatewayDataPlane.swift" "$APP/GatewayAccessPolicyStore.swift" "$APP/GatewayClientPolicy.swift" "$APP/GatewayTableIdentity.swift" "$APP/GatewayDNSChannel.swift" "$APP/DNSPolicySettings.swift" "$APP/L10n.swift" "$APP/GatewayUDPSession.swift" "$APP/GatewayProtocol.swift" "$APP/GatewayHelperClient.swift" "$APP/ProxyRuleEngine.swift" "$APP/LocalProxySocket.swift" "$APP/LocalProxyUpstream.swift" "$APP/GatewayRouting.swift" "$APP/RouteSettings.swift" "$APP/GatewayDNS.swift" "$APP/LocalAddresses.swift" "$DNSBRIDGE" "$DOORBOOK" "$APPLOG" "$APP/ProxyTLS.swift" "$APP/ProxyAuth.swift"
run_test gatewaytable_tests.swift "$APP/GatewayDataPlane.swift" "$APP/GatewayAccessPolicyStore.swift" "$APP/GatewayClientPolicy.swift" "$APP/GatewayTableIdentity.swift" "$APP/GatewayTableReading.swift" "$APP/EngineRulesFromPreferences.swift" "$APP/GatewayDNSChannel.swift" "$APP/DNSPolicySettings.swift" "$APP/L10n.swift" "$APP/GatewayUDPSession.swift" "$APP/GatewayProtocol.swift" "$APP/GatewayHelperClient.swift" "$APP/ProxyRuleEngine.swift" "$APP/LocalProxySocket.swift" "$APP/LocalProxyUpstream.swift" "$APP/GatewayRouting.swift" "$APP/RouteSettings.swift" "$APP/GatewayDNS.swift" "$APP/LocalAddresses.swift" "$DNSBRIDGE" "$DOORBOOK" "$APPLOG" "$APP/ProxyTLS.swift" "$APP/ProxyAuth.swift"
run_test gateway_installer_tests.swift "$APP/GatewayInstaller.swift" "$APP/ToolRunner.swift" "$APP/GatewayHelperClient.swift" "$APP/GatewayProtocol.swift"
run_test menu_tests.swift "$APP/WindowMenuNoise.swift"
# The command in the menu bar that restarts the tunnel: the decision is
# checked on its own, and the places that carry it out are looked at in the
# sources of the app.
run_test menubarrestart_tests.swift "$APP/TunnelRestartByHand.swift" "$APP/TheTunnelThatIsComingUp.swift" "$APP/L10n.swift" "$APP/ProviderChannelSilence.swift"
run_test signature_tests.swift "$APP/WindowMenuNoise.swift"
run_test windowdrawing_tests.swift "$APP/WindowMenuNoise.swift"
run_test toolrunner_tests.swift "$APP/ToolRunner.swift"
run_test localproxysettings_tests.swift "$APP/LocalProxySettings.swift" "$APP/ToolRunner.swift"
run_test extensioninstall_tests.swift "$APP/ExtensionDiagnosis.swift" "$APP/L10n.swift"
run_test installedextension_tests.swift "$APP/InstalledExtension.swift"
run_test extensioncleanup_tests.swift "$APP/ExtensionCleanup.swift" "$APP/ToolRunner.swift"
run_test upstreamwait_tests.swift "$APP/UpstreamWait.swift" "$APP/ToolRunner.swift" "$APP/UpstreamReadiness.swift"
run_test loginstart_tests.swift "$APP/UpstreamWait.swift" "$APP/ToolRunner.swift" "$APP/InstanceLock.swift" "$APP/NetworkReadiness.swift" "$APP/LaunchOrigin.swift"
run_test profilesafety_tests.swift
run_test interfacelist_tests.swift "$APP/InterfaceList.swift"
run_shared_test sockettimeout_tests.swift
# The questions of the helper of the gateway mode: a thread of its own for
# every question, a bounded number of them, and a deadline for every wait.
# The deadline of the wait for a place in the room was found by these tests.
run_shared_test helperquestions_tests.swift
# The books of the door: the line of the road that speaks tls is said when the
# road is skipped and not only when it is asked, and the waits of the ones that
# were answered and the waits of the ones that were not are kept apart.
run_test gateway_doorbook_tests.swift "$DOORBOOK"
# The numbers that reach a socket or a poll.
#
# The rule of the time of a wait is in one place and everything that waits
# goes through it: the test above keeps that shape. This one reads the
# numbers that really reach it out of the source, one call at a time, and
# asks the rule what it does with the numbers that nobody writes down on
# purpose.
run_shared_test programshape_tests.swift
# WP00: the shared contracts of the round 158 work packages and the vNext
# profile schema with the legacy migration. Only shared sources are needed.
run_shared_test wp00_contracts_tests.swift
# WP01: the credential vault, the redacted proxy config and the encrypted
# export; then the loopback broker that serves the DNS relay credentials.
run_test wp01_credentials_tests.swift "$APP/CredentialStore.swift" "$APP/ProxyConfig.swift" "$APP/ProfileEncryption.swift"
run_shared_test wp01_broker_tests.swift
# WP02: the source whitelist and the authentication of the proxy server, the
# protocol answers, the credential store reads and the udp sender policy.
run_test wp02_server_acl_tests.swift "$APP/LocalProxyServer.swift" "$APP/WLocProtocol.swift" "$APP/WLocResponseBuilder.swift" "$APP/WLocPACPortal.swift" "$APP/WLocHTTPSProxy.swift" "$APP/LocalProxySocket.swift" "$APP/LocalProxyUpstream.swift" "$APP/LocalProxyUDPRelay.swift" "$APP/UDPRelayClients.swift" "$APP/LocalProxySettings.swift" "$APP/LocalProxyAccess.swift" "$APP/CredentialStore.swift" "$APP/ProxyConfig.swift" "$APP/LocalAddresses.swift" "$APP/ToolRunner.swift" "$APP/ProxyRuleEngine.swift" "$APP/ProxyTLS.swift" "$APP/ProxyAuth.swift"
# WP03: the read-only diagnostics doctor, the redacted diagnostics bundle
# and the --doctor command line option.
run_test wp03_doctor_tests.swift "$APP/DiagnosticsBundle.swift" "$APP/CLIArguments.swift"
# WP04a: the dry run of the rules and the agreement with the extension and
# the gateway engine. The window of the rule tester and the engine and the
# extension sources are compiled together: the dry run has to read a rule the
# same way both readers read it.
run_test wp04a_ruledryrun_tests.swift "$APP/RuleDryRun.swift" "$APP/ProxyRuleEngine.swift" "$APP/EngineRulesFromPreferences.swift" "$APP/RouteSettings.swift" "$EXT/AppProxyProvider.swift" "$EXT/RuleHitCollector.swift" "$OLDNET" "$EXT/ProxyTargetName.swift" "$EXT/UDPRouteTable.swift" "$EXT/DNSRelayStore.swift" "$EXT/RemoteDNS.swift" "$EXT/Socks5DNSOverTCP.swift" "$EXT/Socks5UDPRelay.swift" "$EXT/DNSPolicy.swift" "$EXT/DNSQueueGate.swift" "$EXT/ChainAction.swift" "$EXT/Socks4Request.swift" "$EXT/FlowFailure.swift" "$EXT/ProviderDiagnostics.swift" "$EXT/LiveFlowRegistry.swift" "$EXT/ProxyAppIdentity.swift" "$EXT/ChainHealth.swift" "$EXT/ChainHealthProbe.swift" "$EXT/RouteOptions.swift" "$EXT/UpstreamConnection.swift" "$EXT/InterfaceWatcher.swift" "$EXT/DirectUDPSession.swift" "$EXT/TrafficDumpRuntime.swift"
# WP05: the gateway access policy, its protocol capability and fail-closed
# check, the rules the filter makes for it, and the second line of admission
# in the app.
run_test wp05_gateway_acl_tests.swift "$APP/GatewayProtocol.swift" "$APP/GatewayAccessPolicyStore.swift" "$HELPER/GatewayFilter.swift" "$HELPER/GatewayAnchor.swift" "$APP/ToolRunner.swift" "$HELPER/GatewayNetwork.swift" "$HELPER/GatewayEnablePlan.swift" "$HELPER/GatewayRulesPlan.swift" "$APP/RouteSettings.swift"


# WP04b: the stable rule id on the wire, the collector of the hits of the
# extension, the log fallback and the batch of the provider channel, and the
# store of the app that merges the sources by the stable id.
run_test wp04b_rulehits_tests.swift "$APP/RuleHitStore.swift" "$APP/RuleManager.swift" "$APP/EngineRulesFromPreferences.swift" "$APP/ProxyRuleEngine.swift" "$APP/RuleChunks.swift" "$APP/RuleSyncBook.swift" "$APP/RuleSyncDelivery.swift" "$APP/AppLog.swift" "$APP/L10n.swift" "$EXT/RuleHitCollector.swift" "$EXT/AppProxyProvider.swift" "$OLDNET" "$EXT/ProxyTargetName.swift" "$EXT/UDPRouteTable.swift" "$EXT/DNSRelayStore.swift" "$EXT/RemoteDNS.swift" "$EXT/Socks5DNSOverTCP.swift" "$EXT/Socks5UDPRelay.swift" "$EXT/DNSPolicy.swift" "$EXT/DNSQueueGate.swift" "$EXT/ChainAction.swift" "$EXT/Socks4Request.swift" "$EXT/FlowFailure.swift" "$EXT/ProviderDiagnostics.swift" "$EXT/LiveFlowRegistry.swift" "$EXT/ProxyAppIdentity.swift" "$EXT/ChainHealth.swift" "$EXT/ChainHealthProbe.swift" "$EXT/RouteOptions.swift" "$EXT/UpstreamConnection.swift" "$EXT/InterfaceWatcher.swift" "$EXT/DirectUDPSession.swift" "$EXT/TrafficDumpRuntime.swift"
# WP07: the policy of a proxy chain (ordered chain, failover, load balancing),
# its sticky and weighted choices, its fallback, the probe settings, the
# health line with the time of the probe, and the policy on the wire of the
# app, the profile and the command line.
run_test wp07_chainpolicy_tests.swift "$EXT/ChainHealth.swift" "$EXT/ChainHealthProbe.swift" "$EXT/ChainAction.swift" "$APP/ProxyChain.swift" "$APP/ProxyConfig.swift" "$APP/CredentialStore.swift" "$APP/ProfileExchange.swift" "$APP/CLIArguments.swift" "$APP/CLIProfile.swift" "$APP/CLIText.swift" "$APP/PPXImporter.swift" "$APP/L10n.swift" "$APP/RouteSettings.swift" "$APP/ToolRunner.swift" "$APP/ExtensionLogReader.swift" "$APP/DNSStatusLine.swift" "$APP/ProxyTLS.swift" "$APP/ProxyAuth.swift"
# WP08: the client identity of a rule (addresses, subnets, MACs), its shape
# on the wire and in the preferences, the identity of the table and of the
# list, and the limits and the labels of the clients of the gateway.
run_test wp08_gateway_identity_tests.swift "$APP/ProxyRuleEngine.swift" "$APP/EngineRulesFromPreferences.swift" "$APP/GatewayTableIdentity.swift" "$APP/GatewayClientPolicy.swift" "$APP/GatewayAccessPolicyStore.swift"
# WP09: the CLI automation options, the check report, the JSON answers and
# the local control channel (real unix socket in a private temporary folder).
run_test wp09_cli_automation_tests.swift "$APP/CLIArguments.swift" "$APP/CLIProfile.swift" "$APP/CLIText.swift" "$APP/CLIControl.swift" "$APP/ControlChannel.swift" "$APP/PPXImporter.swift" "$APP/ProxyChain.swift" "$APP/ProxyConfig.swift" "$APP/CredentialStore.swift" "$APP/ProfileExchange.swift" "$APP/L10n.swift" "$APP/RouteSettings.swift" "$APP/ProxyTLS.swift" "$APP/ProxyAuth.swift"
# WP10a: HTTPS proxy (TLS to the proxy): the config and CLI shape, the TLS
# contract fields and fingerprint normalization, the chain and UDP rules with
# https as an HTTP-class last hop, and the source guards that the TLS session
# is always used and no switch skips the certificate verification.
run_test wp10a_httpsproxy_tests.swift "$APP/ProxyConfig.swift" "$APP/CredentialStore.swift" "$APP/ProfileExchange.swift" "$APP/ProxyTLS.swift" "$APP/ProxyChain.swift" "$APP/ProxyRuleEngine.swift" "$APP/CLIProfile.swift" "$APP/PPXImporter.swift" "$APP/L10n.swift" "$APP/RouteSettings.swift" "$APP/GatewayCoverage.swift" "$EXT/ChainAction.swift" "$APP/ProxyAuth.swift"


# WP06: the throughput timeline and the digest of the statistics page, the
# CSV and JSON export, the filter of the live connections and the words of
# the menu bar.
run_test wp06_stats_tests.swift "$APP/StatisticsTimeline.swift" "$APP/StatisticsExport.swift" "$APP/LiveConnectionFilter.swift"

# WP11: the cross-platform profile exchange (legacy macOS, Windows/Linux
# PascalCase, schemaVersion 2), the CLI profile of a document, and the signed
# profile subscription with an injected fetcher (no network).
run_test wp11_profile_exchange_tests.swift "$APP/ProfileExchange.swift" "$APP/ProfileSubscription.swift" "$APP/CLIProfile.swift" "$APP/CLIArguments.swift" "$APP/PPXImporter.swift" "$APP/ProxyChain.swift" "$APP/ProxyConfig.swift" "$APP/ProxyTLS.swift" "$APP/CredentialStore.swift" "$APP/L10n.swift" "$APP/RouteSettings.swift" "$APP/ProxyAuth.swift"

# WP12: the traffic dump (settings, filter, bounded buffer, pcap, JSONL,
# atomic export, the extension runtime and the hot-path source guards).
run_test wp12_trafficdump_tests.swift "$EXT/TrafficDumpRuntime.swift"

# WP10b: the enhanced proxy authentication (challenge parsing, Basic/Digest/
# NTLM/Kerberos, the authentication URL template, the interactive prompt
# bridge, redaction, diagnostics, the profile/CLI/extension wire and the hooks).
run_test proxyauth_tests.swift "$APP/ProxyAuth.swift" "$APP/ProxyTLS.swift" "$APP/ProxyConfig.swift" "$APP/CredentialStore.swift" "$APP/CLIProfile.swift" "$APP/CLIArguments.swift" "$APP/CLIText.swift" "$APP/PPXImporter.swift" "$APP/ProxyChain.swift" "$APP/ProfileExchange.swift" "$APP/L10n.swift" "$APP/RouteSettings.swift" "$APP/ProxyRuleEngine.swift"


# WP13b: the temporary manual override (validation, the override rule, the
# expiry driven by the supplied clock, the exact restore, the safe log lines
# and the app hooks).
run_test manualoverride_tests.swift "$APP/ManualOverride.swift" "$APP/ProxyRuleEngine.swift" "$APP/EngineRulesFromPreferences.swift"

# WP14: the ipv6 and udp side of the gateway mode: the rules of the filter of
# the ipv6 family and the fail-closed block, the ipv6 network of a card, the
# dns answers of both families, the ipv6 resolvers of the dns policy, the keys
# of the datagram flows and the ends of an ipv6 connection.
run_test gateway_ipv6udp_tests.swift "$APP/GatewayProtocol.swift" "$APP/GatewayAccessPolicyStore.swift" "$HELPER/GatewayFilter.swift" "$HELPER/GatewayAnchor.swift" "$APP/ToolRunner.swift" "$HELPER/GatewayNetwork.swift" "$HELPER/GatewayEnablePlan.swift" "$HELPER/GatewayRulesPlan.swift" "$APP/GatewayClientPolicy.swift" "$APP/GatewayTableIdentity.swift" "$APP/GatewayDataPlane.swift" "$APP/GatewayDNSChannel.swift" "$APP/DNSPolicySettings.swift" "$APP/L10n.swift" "$APP/GatewayUDPSession.swift" "$APP/GatewayHelperClient.swift" "$APP/ProxyRuleEngine.swift" "$APP/LocalProxySocket.swift" "$APP/LocalProxyUpstream.swift" "$APP/GatewayRouting.swift" "$APP/RouteSettings.swift" "$APP/GatewayDNS.swift" "$APP/LocalAddresses.swift" "$DNSBRIDGE" "$DOORBOOK" "$APPLOG" "$APP/ProxyTLS.swift" "$APP/ProxyAuth.swift"
run_test ipv6ra_tests.swift "$APP/GatewayProtocol.swift" "$APP/ToolRunner.swift" "$APP/GatewayRouterAdvertisementStore.swift" "$HELPER/GatewayNetwork.swift" "$HELPER/GatewayRouterAdvertisement.swift"
run_test ipv6userforwarder_tests.swift "$HELPER/IPv6WebPacketRewriter.swift"
run_test ipv4userforwarder_tests.swift "$SHARED/AccessControlPolicy.swift" "$HELPER/IPv4WebPacketRewriter.swift" "$HELPER/GatewayNetwork.swift" "$APP/LocalAddresses.swift"
run_test wloc_tests.swift "$APP/WLocProtocol.swift" "$APP/WLocSettings.swift" "$APP/WLocNetwork.swift" "$APP/WLocCertificateStore.swift" "$APP/WLocPACPortal.swift" "$APP/WLocResponseBuilder.swift" "$APP/WLocHTTPSProxy.swift" "$APP/LocalAddresses.swift" "$APP/LocalProxySocket.swift" "$APP/ToolRunner.swift"
# The name in the greeting of QUIC: the Initial packet of both versions, the
# keys from the connection id, and the name in the first packet of a client.
run_shared_test quicinitial_tests.swift

# WP13a: the outbound network interface bound to one rule (the rule model,
# the engine rules and the dry run, the payload and identity, the extension
# decode and connection creation, and the source guards).
run_test ruleinterface_tests.swift "$APP/ProxyRuleEngine.swift" "$APP/EngineRulesFromPreferences.swift" "$APP/RuleDryRun.swift" "$APP/RouteSettings.swift" "$APP/RuleManager.swift" "$APP/RuleChunks.swift" "$APP/RuleSyncBook.swift" "$APP/RuleSyncDelivery.swift" "$APP/AppLog.swift" "$APP/L10n.swift" "$EXT/AppProxyProvider.swift" "$EXT/RuleHitCollector.swift" "$OLDNET" "$EXT/ProxyTargetName.swift" "$EXT/UDPRouteTable.swift" "$EXT/DNSRelayStore.swift" "$EXT/RemoteDNS.swift" "$EXT/Socks5DNSOverTCP.swift" "$EXT/Socks5UDPRelay.swift" "$EXT/DNSPolicy.swift" "$EXT/DNSQueueGate.swift" "$EXT/ChainAction.swift" "$EXT/Socks4Request.swift" "$EXT/FlowFailure.swift" "$EXT/ProviderDiagnostics.swift" "$EXT/LiveFlowRegistry.swift" "$EXT/ProxyAppIdentity.swift" "$EXT/ChainHealth.swift" "$EXT/ChainHealthProbe.swift" "$EXT/RouteOptions.swift" "$EXT/UpstreamConnection.swift" "$EXT/InterfaceWatcher.swift" "$EXT/DirectUDPSession.swift" "$EXT/TrafficDumpRuntime.swift"

# The book of the tests.
#
# The old book says how many places each test checked the last time it ran.
# The new book says how many places it checks now. The two are compared:
# a test that checks fewer things has lost something, and a test that is not
# run at all has been left behind. Neither of them is a test that fails:
# they are tests that quietly do less.
echo ""
echo "=== the book of the tests ==="
book_compare "$OLD_BOOK" "$NEW_BOOK" "$ONLY"
echo "  the places where the checks are made: $CHECKS"
echo "  the checks that were lost:           $LOST"
echo "  the tests that are gone:             $MISSING"
echo "  the tests that check nothing:        $ZERO"
echo "  the tests that say something else:   $CHANGED"

if [ -z "$ONLY" ]; then
  # the new book is written down, so that the next run has something to
  # compare itself with. When nothing changed, the file comes out the same and
  # the tree stays clean.
  book_write "$NEW_BOOK" "$BOOK"
else
  # One test was asked for. The book is not written: a book that holds one
  # test out of seventy-eight would be a lie, and the next full run would
  # think that seventy-seven tests are gone.
  echo "  (the book was not written: only one test was run)"
fi

echo ""
echo "=== the summary ==="
echo "  the tests that were built and passed: $PASSED"
echo "  the tests that were built and failed: $FAILED"
echo "  the tests that did not build:         $NOT_BUILT"
echo "  the places where the tests check:     $CHECKS"
echo "  the things the tests said:            $SAID"
# A test that says something else than it used to say is a test that quietly
# does something else: the check is there and it is not the same check any
# more. It is said out loud, and the run does not pass.
if [ "$FAILED" = "0" ] && [ "$NOT_BUILT" = "0" ] && [ "$LOST" = "0" ] && [ "$MISSING" = "0" ] && [ "$ZERO" = "0" ] && [ "$CHANGED" = "0" ]; then
    echo "=== every logic test of the list passed ==="
    exit 0
fi
echo "=== there is something that is not green ==="
exit 1
