# shell
ln -snf ~/dotfiles/bash/bashrc/default.sh ~/.bashrc
ln -snf ~/dotfiles/bash/.bash_profile ~/.bash_profile
ln -snf ~/dotfiles/bash/utils ~/.bash_utils
ln -snf ~/dotfiles/.inputrc ~/.inputrc

# software
mkdir -p ~/.config
ln -snf ~/dotfiles/vim ~/.vim
ln -snf ~/dotfiles/osx/.latexmkrc ~/.latexmkrc
ln -snf ~/dotfiles/ipython ~/.ipython
ln -snf ~/dotfiles/rift ~/.config/rift
ln -snf ~/dotfiles/hammerspoon ~/.hammerspoon
ln -snf ~/dotfiles/ghostty ~/.config/ghostty
ln -snf ~/dotfiles/rex ~/.config/rex
ln -snf ~/dotfiles/karabiner ~/.config/karabiner
ln -snf ~/dotfiles/lazygit ~/.config/lazygit
ln -snf ~/dotfiles/mc ~/.config/mc
ln -snf ~/dotfiles/litenvim/ ~/.config/nvim
ln -snf ~/dotfiles/tmux ~/.config/tmux
ln -snf ~/dotfiles/tmux/tmux.conf.local ~/.config/tmux/tmux.conf
ln -snf ~/dotfiles/pi ~/.pi

# macos text system keybindings (C-d/C-u page down/up, e.g. in Alfred)
mkdir -p ~/Library/KeyBindings
ln -snf ~/dotfiles/macos/DefaultKeyBinding.dict ~/Library/KeyBindings/DefaultKeyBinding.dict
