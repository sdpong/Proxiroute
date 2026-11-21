#!/usr/bin/perl
# The number of places where a test checks something.
#
# A test says what it checked by saying a line for each check. Those lines
# are counted at the time of the run, and that number moves with the data: a
# test that checks every string of the table of the texts says one line for
# each string of the table, and the table grows and shrinks with the texts.
# A book that counts the lines says that the test lost a check when a text
# was taken away, and the test did not lose anything.
#
# So the book counts the places where the checks are made: the calls of the
# helpers of the test.
#
# The helpers of a test are found by the test itself. A function whose body
# counts a failure or gives up is a helper, and nothing has to be written
# down anywhere: a test that makes its own helper is counted too.
#
# The answer is one number: the number of the calls, for the file that is
# given.
use strict;
use warnings;

# The way of counting.
#
# The number that this tool gives is only worth comparing with the numbers
# that the same way of counting gave. The way changed once: the braces of the
# strings and of the comments were counted too, and four functions of one
# test were taken for helpers of it because the reading of their bodies went
# past their own end. The book of the tests was counting thirteen checks that
# were never made.
#
# The number of the way is asked for with --method, and it is written in the
# book of the tests. When the way changes, the book says that the numbers of
# the old book and the numbers of the new one are not the same kind of
# number, and it does not say that any check was lost.
my $METHOD = 2;
if (defined $ARGV[0] && $ARGV[0] eq "--method") {
    print "$METHOD\n";
    exit 0;
}

my $file = $ARGV[0];
open(my $fh, '<', $file) or die "cannot open $file: $!";
my @lines = <$fh>;
close($fh);

# The code of the file, with the strings and the comments taken away.
#
# A brace that is written inside a string is not a brace of the code: it is a
# picture of a brace. The book used to count the pictures too, and it was
# wrong in a way that nobody could see: the body of a function that held a
# pattern like "\\{" was never closed, the reading of it went on to the end of
# the file, and the function was taken for a helper of the test because the
# end of the file holds a failure. Four functions of one test were taken for
# helpers, and the calls of them were counted as checks that the test makes.
# The book said that the test checked sixteen things, and it checked twelve.
#
# The same thing happens the other way round: a helper whose body holds a "}"
# in a string was read as a helper that stops early, and the failure that is
# in the body of it was never seen, so the calls of it were not counted.
#
# So the strings and the comments are taken away before anything is counted.
# What is left is the code, and the lines of it are the lines of the file.
my $code = code_of(join("", @lines));
my @code = split(/\n/, $code, -1);
pop @code if @code > @lines;

# The helpers of the test: the functions that say a check failed.
#
# The body of a function is read until the braces of it are closed, and not
# until the first brace that closes: a helper that says "ok" in one branch
# and "FAIL" in the other one has a "}" in the middle of it, and the body
# that stops there is not the body of the helper. The failure of such a
# helper was found the hard way: the book said that six tests checked
# nothing at all, and they checked 39, 39, 9, 38, 11 and 11 things.
#
# The ways of saying that a check failed are more than one, and a test that
# uses another way must not fall out of the book: it would look like a test
# that checks nothing. The ways that are written down here are:
#   fails += 1        the counter of the failures
#   failures += 1     the same with another name
#   exit(1)           the test gives up
#   fatalError(...)   the program stops with a message
#   assertionFailure(...)  and preconditionFailure(...)  the same
#   XCTFail(...)      the way of XCTest
my %helper;
for (my $i = 0; $i < @code; $i++) {
    next unless $code[$i] =~ /^func\s+([A-Za-z_][A-Za-z0-9_]*)\s*\(/;
    my $name = $1;
    my $body = "";
    my $depth = 0;
    my $j = $i;
    my $closed = 0;
    while ($j < @code) {
        my $line = $code[$j];
        $body .= $line;
        my $opens = ($line =~ tr/{//);
        my $closes = ($line =~ tr/}//);
        $depth += $opens - $closes;
        # the function is closed: the body is whole
        if ($depth <= 0 && $j > $i) { $closed = 1; last; }
        $j++;
    }
    # A body that is not closed is a body that was not read: the reading of it
    # went past the end of the function, and what it found there belongs to
    # another function. The number of the checks of the file is not to be
    # trusted when that happens, so no number is given at all: the tool says
    # that it could not count, and the run stops.
    #
    # It used to be a quiet skip, and the quiet skip was how the book of the
    # tests came to be wrong: four functions of one test were read past their
    # own end, and the failure that is at the end of the file made them look
    # like helpers of the test.
    if (!$closed) {
        print STDERR "the body of $name does not close in $file\n";
        print STDERR "the checks of $file could not be counted\n";
        exit 1;
    }
    $helper{$name} = 1 if $body =~ /fails\s*\+=|failures\s*\+=|exit\s*\(\s*1\s*\)|
                            fatalError\s*\(|assertionFailure\s*\(|preconditionFailure\s*\(|XCTFail\s*\(/x;
}

# The calls of the helpers.
#
# The line of the definition of a helper is not a call of it, and a name
# that is a part of another name is not a call of it either. A call that is
# written inside a string or inside a comment is not a call of anything: the
# strings and the comments are not there any more.
my $count = 0;
for my $line (@code) {
    for my $name (keys %helper) {
        # a call is not the word in front of a parenthesis that follows the
        # word "func": that one is the definition
        while ($line =~ /(?<!func )(?<![A-Za-z0-9_])\Q$name\E\s*\(/g) {
            $count++;
        }
    }
}

print "$count\n";

# The code of the text: the strings and the comments are taken out of it.
#
# The strings of Swift come in four shapes: "one line", """more lines""",
# #"raw"# and ##"raw more lines"##. A string can hold an interpolation, and
# the code of the interpolation is code, so it is kept: the braces of it are
# braces of the program.
#
# The comments are of two shapes as well: the ones that go to the end of the
# line, and the ones that stand between the stars. The ones between the
# stars can stand in one another, and the reading of them counts how deep it
# is.
sub code_of {
    my ($text) = @_;
    my $len = length($text);
    my $i = 0;
    my $out = "";
    my @state = ("code");
    my $block = 0;    # how deep the comments between the stars are
    my $hashes = 0;   # the number of hashes of a raw string
    my $paren = 0;    # how deep the brackets of an interpolation are
    while ($i < $len) {
        my $c = substr($text, $i, 1);
        my $two = substr($text, $i, 2);
        my $top = $state[-1];
        if ($top eq "code") {
            if ($two eq "//") { push @state, "line"; $i += 2; next; }
            if ($two eq "/*") { push @state, "block"; $block = 1; $i += 2; next; }
            if ($c eq "#") {
                my $h = 0;
                while (substr($text, $i + $h, 1) eq "#") { $h++; }
                if (substr($text, $i + $h, 1) eq "\"") {
                    $hashes = $h;
                    push @state, "raw";
                    $i += $h + 1;
                    next;
                }
                $out .= $c;
                $i++;
                next;
            }
            if (substr($text, $i, 3) eq "\"\"\"") { push @state, "more"; $i += 3; next; }
            if ($c eq "\"") { push @state, "string"; $i++; next; }
            $out .= $c;
            $i++;
            next;
        }
        if ($top eq "line") {
            if ($c eq "\n") { pop @state; $out .= "\n"; $i++; next; }
            $out .= " ";
            $i++;
            next;
        }
        if ($top eq "block") {
            if ($two eq "/*") { $block++; $out .= "  "; $i += 2; next; }
            if ($two eq "*/") {
                $block--;
                $out .= "  ";
                $i += 2;
                if ($block == 0) { pop @state; }
                next;
            }
            $out .= ($c eq "\n") ? "\n" : " ";
            $i++;
            next;
        }
        if ($top eq "string") {
            if ($c eq "\\") {
                if (substr($text, $i + 1, 1) eq "(") {
                    push @state, "interp";
                    $paren = 1;
                    $out .= "  ";
                    $i += 2;
                    next;
                }
                $out .= "  ";
                $i += 2;
                next;
            }
            if ($c eq "\"") { pop @state; $out .= " "; $i++; next; }
            $out .= ($c eq "\n") ? "\n" : " ";
            $i++;
            next;
        }
        if ($top eq "more") {
            if ($c eq "\\") {
                if (substr($text, $i + 1, 1) eq "(") {
                    push @state, "interp";
                    $paren = 1;
                    $out .= "  ";
                    $i += 2;
                    next;
                }
                $out .= "  ";
                $i += 2;
                next;
            }
            if (substr($text, $i, 3) eq "\"\"\"") { pop @state; $out .= "   "; $i += 3; next; }
            $out .= ($c eq "\n") ? "\n" : " ";
            $i++;
            next;
        }
        if ($top eq "raw") {
            my $end = "\"" . ("#" x $hashes);
            if (substr($text, $i, length($end)) eq $end) {
                pop @state;
                $out .= " " x length($end);
                $i += length($end);
                next;
            }
            if ($c eq "\\" && substr($text, $i + 1, $hashes) eq ("#" x $hashes)
                && substr($text, $i + 1 + $hashes, 1) eq "(") {
                push @state, "interp";
                $paren = 1;
                $out .= " " x (2 + $hashes);
                $i += 2 + $hashes;
                next;
            }
            $out .= ($c eq "\n") ? "\n" : " ";
            $i++;
            next;
        }
        # the code of an interpolation: it is code
        if ($top eq "interp") {
            if ($two eq "//") { push @state, "line"; $i += 2; next; }
            if ($two eq "/*") { push @state, "block"; $block = 1; $i += 2; next; }
            if (substr($text, $i, 3) eq "\"\"\"") { push @state, "more"; $i += 3; next; }
            if ($c eq "\"") { push @state, "string"; $i++; next; }
            if ($c eq "(") { $paren++; $out .= $c; $i++; next; }
            if ($c eq ")") {
                $paren--;
                if ($paren == 0) { pop @state; } else { $out .= $c; }
                $i++;
                next;
            }
            $out .= $c;
            $i++;
            next;
        }
    }
    return $out;
}
