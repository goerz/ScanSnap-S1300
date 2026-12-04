# SPDX-FileCopyrightText: 2026 Michael Goerz
# SPDX-License-Identifier: MIT
#
# The grid targets, Letter and A4, from grid.tex with LuaLaTeX.

all: scansnap-grid-letter.pdf scansnap-grid-a4.pdf

scansnap-grid-letter.pdf: grid.tex
	lualatex -interaction=nonstopmode -halt-on-error -jobname=scansnap-grid-letter grid.tex >/dev/null
	lualatex -interaction=nonstopmode -halt-on-error -jobname=scansnap-grid-letter grid.tex >/dev/null

scansnap-grid-a4.pdf: grid.tex
	lualatex -interaction=nonstopmode -halt-on-error -jobname=scansnap-grid-a4 "\def\papersize{a4}\input{grid.tex}" >/dev/null
	lualatex -interaction=nonstopmode -halt-on-error -jobname=scansnap-grid-a4 "\def\papersize{a4}\input{grid.tex}" >/dev/null

clean:
	rm -f *.aux *.log

.PHONY: all clean
