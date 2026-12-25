#!/usr/bin/perl
# desktop.pl COMMAND: what Rift runs for the window keys, see config.toml.
#
#   move, focus, send, toggle, serve   desktop.swift explains these
#   number                             the menu bar number, desktop-number.swift
#
# Builds the Swift programs when they're missing or changed. Key presses go to
# the helper (`serve`); if it doesn't answer, the command runs by itself and a
# new helper starts for the next one.
use strict;
use warnings;
use Fcntl ':flock';
use Socket;

my $cache = "$ENV{HOME}/.cache/rift";
mkdir "$ENV{HOME}/.cache";
mkdir $cache, 0700;

my $command = $ARGV[0] // '';
if ($command eq 'number') {
  my $program = build('desktop-number');
  system '/usr/bin/pkill', '-x', 'desktop-number';
  exec $program;
}
exec build('desktop'), @ARGV unless $command =~ /^(move|focus|send|toggle)$/;

# One at a time: a send takes about a second, and several at once would undo
# each other. The newest press may wait for the one running, more are dropped.
$^F = 255; # a command run from here keeps the lock until it ends
open my $waiting, '>', "$cache/waiting.lock" or die $!;
open my $running, '>', "$cache/running.lock" or die $!;
unless (flock $running, LOCK_EX | LOCK_NB) {
  flock $waiting, LOCK_EX | LOCK_NB or exit;
  local $SIG{ALRM} = sub { exit };
  alarm 3; # later than this it's no longer what you meant
  flock $running, LOCK_EX or exit;
}
close $waiting;
alarm 30; # a stuck one must not block the keys for good

exit if ask(@ARGV);
my $program = build('desktop');
unless (fork // 1) {
  close $running;
  open STDIN, '<', '/dev/null';
  open STDOUT, '>', '/dev/null';
  open STDERR, '>', '/dev/null';
  exec $program, 'serve';
}
exec $program, @ARGV;

# True if the helper took it. Without a "got it" in 0.3 s it did nothing.
sub ask {
  local $SIG{PIPE} = 'IGNORE';
  socket my $helper, PF_UNIX, SOCK_STREAM, 0 or return;
  connect $helper, pack_sockaddr_un("$cache/desktop.sock") or return;
  syswrite $helper, join("\t", @_) . "\n" or return;
  my ($ready, $answer) = ('', '');
  vec($ready, fileno $helper, 1) = 1;
  select($ready, undef, undef, 0.3) > 0 && sysread $helper, $answer, 7 or return;
  1 while sysread $helper, $answer, 64; # until it's done
  return 1;
}

# A program carries its source's date, so any other date means it's out of date.
sub build {
  my ($source, $program) = ("$ENV{HOME}/.config/rift/$_[0].swift", "$cache/$_[0]");
  my $date = (stat $source)[9] // die "no $source\n";
  return $program if -x $program && (stat _)[9] == $date;
  my $new = "$program.$$";
  if (system('/usr/bin/swiftc', '-O', $source, '-o', $new) == 0) {
    utime $date, $date, $new;
    rename $new, $program or die $!;
  } else {
    -x $program or exit 1;
    utime $date, $date, $program; # keep the old one until the next change
  }
  return $program;
}
