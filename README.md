Hexmode - Hex editing in Vim
============================

Edit binary files as hex in Vim or Neovim. The buffer shows the output of `xxd`.
When you save, the plugin converts it back so the file gets the real bytes.

You need Vim 7.4 or newer, or Neovim 0.5 or newer. You also need `xxd`, which
normally comes with Vim. Some Linux distributions have a separate `xxd` package.


Installation
------------

Use your plugin manager, e.g. with [vim-plug][vim-plug]:

    Plug 'fidian/hexmode'

Or use Vim's built-in packages:

    git clone https://github.com/fidian/hexmode.git ~/.vim/pack/plugins/start/hexmode

For Neovim, clone to `~/.local/share/nvim/site/pack/plugins/start/hexmode`.


Usage
-----

Open a file in binary mode and it is shown as hex:

    vim -b some_file.jpg

Use `:Hexmode` to switch between hex and normal editing at any time. There is no
default mapping. To add one:

    nnoremap <leader>h :Hexmode<CR>

Compare two files as hex with `vim -d -b file1 file2`. If they are open already,
use `:windo Hexmode`, because `:Hexmode` only changes the current window.

The byte under the cursor is highlighted in the other column. This also works
for the visual selection.

Things to know when editing:

* Change the hex digits. Changes in the text column on the right are ignored.
* Change bytes in place. Every line starts with its position in the file. You can
  add and delete bytes at the end of the file. To do that in other places, leave
  hex mode first.
* If a line has wrong digits or a wrong position, the file is not written and you
  see an error message. `:w!` writes it anyway. Then `xxd` skips what it doesn't
  understand and fills gaps with zeros. `:Hexmode!` does the same when leaving
  hex mode.
* `:w` always writes the real bytes, but a range such as `:1,5w file` and a pipe
  such as `:w !command` use the hex dump as text. That includes
  `:w !sudo tee %`, which damages the file. `:noautocmd w` does too.
* After a crash, recover with `vim -b -r file`. Without `-b` you get the hex dump
  as text.
* Compressed files that Vim's gzip plugin handles are not shown as hex.
* Files inside of archives and remote files can be viewed as hex, but not changed.
* Encrypted files (`:X`) can't be shown as hex.
* 'undofile' is turned off for buffers that were in hex mode, and saving removes
  folds that you made by hand.


Options
-------

Set these in your vimrc.

Open files that match these patterns in hex mode:

    let g:hexmode_patterns = '*.bin,*.exe,*.dat,*.o'

Pass options to `xxd`. This becomes part of a shell command.

    let g:hexmode_xxd_options = '-g 1'

Files opened with options that `xxd` can't reverse, such as `-e` or `-l`, can be
viewed but not saved.

Turn off the highlight for the byte under the cursor:

    let g:hexmode_highlight = 0

Or change its color:

    highlight link HexmodeByte Search


Development
-----------

Run the tests with `test/test`, or `VIM_BIN=nvim test/test` for Neovim. They need
Bash and Python 3.


Credits and License
-------------------

Tyler Akins (the "fidian" guy at GitHub) did *not* write this.  Mad props go out
to Fritzophrenic for fulfilling this need so completely.  Also, look at the
commit log for other contributions that were received after the plugin was
released on GitHub.

The plugin is under a [Creative Commons Attribution-Share Alike License 3.0
(Unported)][cc-by-sa] because the original post was under that license.  Make
sure that all code contributions are also under this license.  Officially, here
is the notice:

> This vim plugin uses material from the ["Improved hex editing"][wiki] article
> on the [Vim Tips Wiki][vimwiki] at [Wikia][wikia] and is licensed under the
> [Creative Commons Attribution-Share Alike License][cc-by-sa].


Alternatives and Enhancements
-----------------------------

You might want to look at [hexman.vim][hexman] for additional functionality.
Also, I'd be happy to accept pull requests if there are some improvements that
you would be willing to submit to the project.


[cc-by-sa]: https://creativecommons.org/licenses/by-sa/3.0/
[hexman]: https://www.vim.org/scripts/script.php?script_id=666
[vim-plug]: https://github.com/junegunn/vim-plug
[vimwiki]: https://vim.fandom.com/
[wiki]: https://vim.fandom.com/wiki/Improved_hex_editing
[wikia]: https://www.fandom.com/
