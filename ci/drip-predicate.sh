#!/bin/sh
# Org rule (drip auto-merge predicate): never auto-merge a bump whose upstream release
# PR is labelled `breaking` or `release` (major); `feature` and `revision` may merge
# on their own once CI is green. Exit 0 = allow auto-merge, non-zero = manual review.
case ",$DRIP_FACT_UPSTREAM_LABELS," in
  *,breaking,*|*,release,*) exit 1 ;;
esac
exit 0
