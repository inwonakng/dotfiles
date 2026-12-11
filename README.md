# Dotfiles

## Setting up:

Use platform specific .sh file in the root directory

**Bash**

After cloning this repository, either symlink the full script like this:

```bash
ln -s $PATH_TO_DOTFILES/bash/bashrc/default.sh $HOME/.bashrc
```

OR just include this line in your existing `.bashrc`:

```bash
source $PATH_TO_DOTFILES/bash/bashrc/extras.sh
```

**Most other things**

Most apps here use the `~/.config` directory as their config home. Symlink the directory something like this:

```bash
ln -sn $PATH_TO_DOTFILES/$APP_NAME $HOME/.config/
```

This will create a directory called `~/.config/$APP_NAME` as a symlink.

Vim is an exception. link to `~/.vim`

## Notes

- You can use conda to install a new git. (symlink the binary to `~/.local/bin/` and it will be picked up next time bashrc is sourced)

## Main Apps & Tools

- [Kitty](https://sw.kovidgoyal.net/kitty/)/[Ghostty](https://ghostty.org)
- [Obsidian](https://obsidian.md/help/) for note taking.
  - [obsidian.nvim](https://github.com/obsidian-nvim/obsidian.nvim) plugin used for desktop neovim integration. Using [templater](https://github.com/silentvoid13/Templater) for templating daily notes (so that it also works on mobile)
- [conda](https://www.anaconda.com/docs/getting-started/miniconda/main) package manager. used for global binaries only
  - [pixi](https://pixi.prefix.dev/latest/) project-based package manager. used for actual projects
- [karabiner](https://karabiner-elements.pqrs.org) keyborad remapper
- [homerow](https://github.com/nchudleigh/homerow#user-guide) vim-like navigation for clicking things
- [scrolla](https://scrolla.app) just for scrolling. It's smoother.
- [Rift](https://github.com/acsandmann/rift/wiki) space manager. used to maintain virtual spaces
- [Rectangle](https://rectangleapp.com) window manager. used to snap windows to the sides of the screen
- [Hammerspoon](https://www.hammerspoon.org) scriptable automation tool. can do arbitrary things
  - right now we use this to add some additional functionalities to rift, such as toggling floating windows.
- [Zotero](https://www.zotero.org) paper manager
  - [Pi research workspace and reader bridge](https://github.com/inwonakng/zotero-tools/blob/main/zotero/README.md): ordinary Pi in
    `~/agents/zotero`, with on-demand current-paper context and PDF images.
- [rex](https://www.superlogical.com/rex/docs) potential tmux alternative mux. starting to add configuration for it.

## Notes

- In order to match the versions of software used across different machines, I am creating symlinks of binaries installed from conda (tmux, git) on machines that I don't have root access on.

```bash
ln -sn $PATH_TO_APP $HOME/.local/bin
```

and in my shell config file, I have added the following line:

```bash
export PATH=$HOME/.local/bin:$PATH
```

so that the binaries under `.local/bin` are found before anything.

### Stuff that can be installed with conda

- vim
- tmux
- git
- ripgrep
- fd-find
- zoxide

Install these in the `(base)` environment, and then create a symlink to the
appropriate `~/.local/bin/$ARCH$` folder

### Installing rex on servers

On servers without sudo, we can use

```

curl -fsSL https://pkgs.superlogical.com/rex/install.sh | sh -s -- --user
```

to install into `~/.local/bin/rex`.

### Prerequisites

**Neovim**

- node (use `./scripts/setup/node.sh` to install using nvm)
- cargo/rustup (install using conda if no sudo)
- fd (symlink fdfind to `~/.local/bin/fd`)
- ripgrep
- tree-sitter-cli (may need to use npm or cargo. apt is very out of date)
- python3-dev (on top of python3)
