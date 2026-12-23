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

# The way of marking the words of a test.
#
# The mark is of the words that a test said. The way it is made is written in
# the book, the same way the way of counting is: two marks of two ways are not
# the same kind of mark, and comparing them says that every test changed when
# not one of them did.
#
# The way changed once: the first way took the lines in the order the test
# said them. A test that walks a table of its own says its lines in the order
# of the table, and the order of a swift dictionary is different in every
# process - so the mark of that test was different in every run, and the book
# said that the test said something else than it used to say. It was true,
# and it was nothing: the test said exactly the same things.
#
# The way 2 takes the lines in order: the mark is of what was said, not of
# the order it was said in.
MARK_METHOD=2
book_mark_method() {
    echo "$MARK_METHOD"
}

# The mark of the words that a test said.
# <the file the test said them in>
#
# The lines are sorted in the C order of the bytes, and not in the order of
# the locale of the machine. The order of the locale is not the same on every
# machine: it puts the capital letters and the punctuation at other places -
# in the en_US order a line with an X in the middle moves to another place -
# so the same words gave two different marks on two machines, and the book
# said that sixteen tests said something else when they said the same thing.
# A mark of the words must be the same mark wherever the run happens.
book_mark() {
    local file="$1"
    case "$MARK_METHOD" in
        1) grep "^[[:space:]]*ok[[:space:]]" "$file" | shasum -a 256 | cut -c1-16 ;;
        2) grep "^[[:space:]]*ok[[:space:]]" "$file" | LC_ALL=C sort | shasum -a 256 | cut -c1-16 ;;
        *) echo "none" ;;
    esac
}

# The way the book that is there was marked in.
#
# A book that does not say is a book whose marks were made in a way that is
# not written down. Such a book is not compared with this one either.
book_written_mark_method() {
    local book="$1"
    local m
    m=$(awk '$1 == "#" && $2 == "mark" && $3 == "method" { print $4; exit }' "$book")
    echo "${m:-none}"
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
  local mark wasmark
  CHECKS=0
  LOST=0
  MISSING=0
  CHANGED=0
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
    while read -r name count mark; do
      case "$name" in \#*|"") continue;; esac
      if [ -n "$only" ] && [ "$name" != "$only" ]; then continue; fi
      CHECKS=$((CHECKS + count))
    done < "$new"
  else
    # The way of marking the words. Two marks of two ways are not the same
    # kind of mark, so a book of another way is not compared with this one.
    local old_mark_method new_mark_method marks_comparable
    old_mark_method=$(book_written_mark_method "$old")
    new_mark_method=$(book_mark_method)
    marks_comparable=0
    if [ "$old_mark_method" = "$new_mark_method" ]; then
      marks_comparable=1
    elif [ "$old_mark_method" = "none" ]; then
      echo "  the book does not say which way the words were marked: the marks are not compared with these"
    else
      echo "  the way of marking changed (the book was marked in the way $old_mark_method, this one in the way $new_mark_method)"
    fi
    while read -r name count mark; do
      case "$name" in \#*|"") continue;; esac
      # only the one test that was asked for
      if [ -n "$only" ] && [ "$name" != "$only" ]; then continue; fi
      CHECKS=$((CHECKS + count))
      was=$(awk -v n="$name" '$1 == n { print $2 }' "$old" | head -1)
      wasmark=$(awk -v n="$name" '$1 == n { print $3 }' "$old" | head -1)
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
      # The words the test said: are they the same words?
      #
      # The number of the checks is the same and the test says something
      # else: the check is still there and it is not the same check any
      # more. It is said out loud, because a check that was weakened says
      # as much as a check that is gone.
      #
      # It happened here: the check of the awaits of swift concurrency was
      # there, and it said that the waits had a limit of their own. The test
      # said the same number of lines as the round before, and it was saying
      # something else: the await was in the test and not in the program.
      if [ "$marks_comparable" = "1" ]; then
        if [ -n "$wasmark" ] && [ "$wasmark" != "none" ] && [ -n "$mark" ] && [ "$mark" != "none" ]; then
          if [ "$mark" != "$wasmark" ]; then
            echo "  !!! $name says something else than it used to say (the mark of its words is $mark, it was $wasmark)"
            CHANGED=$((CHANGED + 1))
          fi
        fi
      fi
    done < "$new"
  fi
  # the tests that were in the book and are not in the run: only when the
  # whole list was run. When one test was asked for, the others were never
  # reached, and that is not the same as being gone.
  if [ -n "$only" ]; then return; fi
  while read -r name count mark; do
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
    echo "#"
    echo "# The third number of a line is the mark of the words the test said."
    echo "# The number of the checks is the same and the words are not the same:"
    echo "# the check is there and it is not the same check any more."
    echo "# method $(book_method)"
    echo "# mark method $(book_mark_method)"
    # the lines of the book are in the C order as well, so that the file
    # written on one machine is the same file on every other machine
    LC_ALL=C sort "$new"
  } > "$book"
}
