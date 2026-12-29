# shell
ln -snf ~/dotfiles/bash/bashrc/default.sh ~/.bashrc
ln -snf ~/dotfiles/bash/.bash_profile ~/.bash_profile
ln -snf ~/dotfiles/bash/utils ~/.bash_utils
ln -snf ~/dotfiles/.inputrc ~/

# software
mkdir -p ~/.config
ln -snf ~/dotfiles/vim ~/.vim
ln -snf ~/dotfiles/litenvim ~/.config/nvim
ln -snf ~/dotfiles/tmux ~/.config/tmux
ln -f ~/dotfiles/tmux/tmux.conf.remote ~/.config/tmux/tmux.conf
ln -snf ~/dotfiles/conda/.condarc ~/
ln -snf ~/dotfiles/rex ~/.config/rex
ln -snf ~/dotfiles/ubipi ~/.config/ubipi
