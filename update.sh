#!/bin/bash
# update.sh — update the ocd installation in OCD_HOME (default ~/.ocd) from this
# checkout. See install.sh, which does the work.
# Unlike install.sh and bin/ocd this doesn't follow symlinks to itself: it is run from
# the checkout, and a third copy of that loop isn't worth it for a symlinked update.sh.
exec "$(dirname "${BASH_SOURCE[0]}")/install.sh" --update "$@"
