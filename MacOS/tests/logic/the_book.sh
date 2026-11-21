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
    sort "$new"
  } > "$book"
}
