.PHONY: test validate install log status

test:
	node --test test/*.test.js

validate:
	omarchy plugin validate $(CURDIR)

install: validate
	omarchy-shell shell rescanPlugins
	omarchy plugin enable vhr.prbuilds right

# The shell log is the only real gate: qmllint exits 255 on these files because
# it cannot resolve qs.*, and qmlformat returns 1 even on clean input.
log:
	journalctl --user -t omarchy-shell -f

status:
	omarchy-shell vhr.prbuilds status | jq .
