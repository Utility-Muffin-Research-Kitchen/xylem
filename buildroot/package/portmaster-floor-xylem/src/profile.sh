# GNU's tools first in a login shell too (over SSH), as a port has them
# (/usr/share/portmaster-floor/env). Not the ports' HOME: that's theirs.
case ":$PATH:" in
*:/usr/gnu/bin:*) ;;
*) export PATH="/usr/gnu/bin:$PATH" ;;
esac
