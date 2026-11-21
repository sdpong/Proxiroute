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

my $file = $ARGV[0];
open(my $fh, '<', $file) or die "cannot open $file: $!";
my @lines = <$fh>;
close($fh);

# The helpers of the test: the functions that say a check failed.
#
# The body of a function is read until the braces of it are closed, and not
# until the first brace that closes: a helper that says "ok" in one branch
# and "FAIL" in the other one has a "}" in the middle of it, and the body
# that stops there is not the body of the helper. The failure of such a
# helper was found the hard way: the book said that six tests checked
# nothing at all, and they checked 39, 39, 9, 38, 11 and 11 things.
my %helper;
for (my $i = 0; $i < @lines; $i++) {
    next unless $lines[$i] =~ /^func\s+([A-Za-z_][A-Za-z0-9_]*)\s*\(/;
    my $name = $1;
    my $body = "";
    my $depth = 0;
    my $j = $i;
    while ($j < @lines) {
        my $line = $lines[$j];
        $body .= $line;
        my $opens = ($line =~ tr/{//);
        my $closes = ($line =~ tr/}//);
        $depth += $opens - $closes;
        # the function is closed: the body is whole
        last if $depth <= 0 && $j > $i;
        $j++;
    }
    $helper{$name} = 1 if $body =~ /fails\s*\+=|failures\s*\+=|exit\s*\(\s*1\s*\)/;
}

# The calls of the helpers.
#
# The line of the definition of a helper is not a call of it, and a name
# that is a part of another name is not a call of it either.
my $count = 0;
for my $i (0 .. $#lines) {
    my $line = $lines[$i];
    for my $name (keys %helper) {
        # a call is not the word in front of a parenthesis that follows the
        # word "func": that one is the definition
        while ($line =~ /(?<!func )(?<![A-Za-z0-9_])\Q$name\E\s*\(/g) {
            $count++;
        }
    }
}

print "$count\n";
