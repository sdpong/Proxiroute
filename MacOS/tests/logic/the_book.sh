#!/bin/bash
# The book of the tests.
#
# Every test has places where it checks something, and the numbers are
# written down in a file that lives in the repository. The next run compares
# itself with that file: a test that checks fewer things than it used to has
# lost something, and that is worth knowing even when it is still green.
#
# It happened here: the run used to stop at the first test that failed, so
# the seventy tests behind it were never reached, and the ones that did not
# build any more were never noticed. The run does not stop any more, and
# this book is the second half of the answer: it says what was reached.
#
# The two functions here are used by run.sh, and they can be used on their
# own: that is how they are proved to be able to tell the difference between
# a test that lost something and a test that did not.

# The way the checks of a test are counted.
#
# The numbers of the book are only worth comparing with each other when they
# were counted the same way. The way changed once: the braces of the strings
# and of the comments were counted too, and the book was counting thirteen
# checks that were never made. When the way changes, the numbers of the old
# book and the numbers of the new one are not the same kind of number, and
# comparing them would say that checks were lost when none were.
#
# So the way is written in the book, and a book of another way is not
# compared with this one: the run says that the way changed, and the book is
# written again with the numbers of the new way.
#
# The way is asked of the tool that counts, so that the tool and the book
# cannot say different things about it.
#
# The line with the way and the numbers are written together, by book_write,
# and by nothing else. A person who writes the way into the book by hand
# makes a book that says it was counted in a way it was not counted in, and
# the next run compares numbers that are not the same kind of number. That
# was done once, on purpose, to see what happens: the run said that four
# checks were lost, and they were not lost.
BOOK_TOOL="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/count_the_checks.pl"
book_method() {
    local m
    m=$(perl "$BOOK_TOOL" --method 2>/dev/null)
    echo "${m:-0}"
}

# The way the book that is there was counted with.
#
# A book without the line is a book of a way that is not written down. Such a
# book is not compared with this one either: its numbers were counted in the
# old way, and the old way counted thirteen checks that were never made.
#
# The difference between "the book does not say which way it was counted in"
# and "the book was counted in another way" is told apart, because the first
# one is the state of the repository before this change, and the second one
# is what happens the next time the way is changed.
book_written_method() {
    local book="$1"
    local m
    m=$(awk '$1 == "#" && $2 == "method" { print $3; exit }' "$book")
    # an empty answer means: the book does not say, and that is not this way
    echo "${m:-none}"
}

# Compares the old book with the new one and says what it found.
# <the old book> <the new book> [the name of the one test to look at]
#
# The counters are left in the environment: CHECKS, LOST and MISSING.
#
# The third argument is there for the run that is asked to do one test only:
# the other tests are not run, so they are not compared, and they are not
# counted as gone either. They are still there.
book_compare() {
  local old="$1" new="$2" only="${3:-}"
  local name count was
  CHECKS=0
  LOST=0
  MISSING=0
  # the ways of counting the old book and this one
  local old_method new_method
  old_method=$(book_written_method "$old")
  new_method=$(book_method)
  if [ "$old_method" != "$new_method" ]; then
    # the numbers of the two books are not the same kind of number: nothing is
    # said to be lost, and the book is written again with the numbers of the
    # way of this time.
    if [ "$old_method" = "none" ]; then
      echo "  the book does not say which way it was counted in: its numbers are not compared with these"
    else
      echo "  the way of counting changed (the book was counted in the way $old_method, this one in the way $new_method)"
    fi
    echo "  the numbers of the old book and the numbers of this one are not compared"
    # the number of the places where the checks are made is still told: it is
    # the number of this run, and it does not depend on the old book.
    while read -r name count; do
      case "$name" in \#*|"") continue;; esac
      if [ -n "$only" ] && [ "$name" != "$only" ]; then continue; fi
      CHECKS=$((CHECKS + count))
    done < "$new"
  else
  while read -r name count; do
    case "$name" in \#*|"") continue;; esac
    # only the one test that was asked for
    if [ -n "$only" ] && [ "$name" != "$only" ]; then continue; fi
    CHECKS=$((CHECKS + count))
    was=$(awk -v n="$name" '$1 == n { print $2 }' "$old" | head -1)
    if [ -z "$was" ]; then
      # a test that was not in the book: it is a new one
      echo "  a new test: $name checks $count things"
    elif [ "$count" -lt "$was" ]; then
      # a test that checks fewer things: it has lost something
      echo "  !!! $name checks $count things, it used to check $was"
      LOST=$((LOST + was - count))
    elif [ "$count" -gt "$was" ]; then
      echo "  $name checks $count things, it used to check $was"
    fi
  done < "$new"
  fi
  # the tests that were in the book and are not in the run: only when the
  # whole list was run. When one test was asked for, the others were never
  # reached, and that is not the same as being gone.
  if [ -n "$only" ]; then return; fi
  while read -r name count; do
    case "$name" in \#*|"") continue;; esac
    if ! grep -q "^$name " "$new"; then
      # a test that was in the book and is not in the run: it is gone
      echo "  !!! $name is not run any more (it used to check $count things)"
      MISSING=$((MISSING + 1))
    fi
  done < "$old"
}

# Writes the new book down.
# <the new book> <the book>
#
# When nothing changed the file comes out the same and the tree stays clean.
book_write() {
  local new="$1" book="$2"
  {
    echo "# The book of the tests: how many places each test checks."
    echo "# The runner writes this file after every run and compares itself with"
    echo "# the file that was there before. A test that checks fewer things than"
    echo "# it used to has lost something, and that is worth knowing even when"
    echo "# it is still green."
    echo "# method $(book_method)"
    sort "$new"
  } > "$book"
}
