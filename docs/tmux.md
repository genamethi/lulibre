# Using lulibre in tmux

Lulibre runs in tmux. Enable mouse input in tmux.conf if you use the mouse:

```tmux
set -g mouse on
```

Copies use `tmux load-buffer -w`: the text reaches a tmux buffer and, when
`set-clipboard` permits it, the outer terminal's clipboard.

## Page images

With `blitter=auto`, lulibre asks notcurses which graphics the terminal
supports. Real pixels require support throughout the chain: the outer
terminal, tmux and notcurses. Block characters remain available with
`blitter=half`; select this explicitly when diagnosing image problems.

An image-enabled tmux build can display Kitty graphics. The development
branch used for this setup is `4902-image-support`, built with
`--enable-images`. Its upstream discussion is
[tmux PR 5445](https://github.com/tmux/tmux/pull/5445).
This is a branch-specific setup, rather than a requirement for using lulibre.
Review the upstream status before choosing a build.

For Arch users building `tmux-git`, the local yay hook used to validate this
setup changes the PKGBUILD's source to that branch, adds `libpng`, `zlib`
and `systemd-libs`, and appends `--enable-images --enable-systemd` to
`_addconfigureflags`. The systemd option belongs to that packaging setup;
image support is enabled by `--enable-images`. A package name ending in
`-git` alone does not establish which branch or build options it uses.

## Notcurses startup

The companion `notcurses-git` build patches terminal-response parsing in
`src/lib/in.c`. It accepts tmux's extended primary device-attributes reply
and negative XTSMGRAPHICS replies with a numeric parameter, rather than
only the literal zero case. Without the appropriate parser support,
notcurses can wait during terminal initialization. See
[notcurses issue 2736](https://github.com/dankamongmen/notcurses/issues/2736).
Check the installed notcurses source before applying a patch: upstream may
already contain the fix.

After rebuilding tmux, test with a fresh, separate server so an older server
process does not keep running the previous binary:

```sh
tmux -L lulibre-images -f /dev/null new-session
```

Inside that server, start lulibre against a test library and open the page
preview with `blitter=auto`. Check navigation, resizing and overlapping
windows as well as the first image. Compare with the same terminal outside
tmux. A text-only PTY test verifies input and panel behavior, but does not
verify Kitty image rendering.
