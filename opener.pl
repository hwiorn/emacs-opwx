#!/usr/bin/env perl
$#ARGV < 0 && die "no arguments";

use POSIX;
POSIX::setsid or die "setsid: $!";
my $pid = fork();
if($pid < 0) {
    die "fork: $!";
} elsif ($pid) {
    exit 0;
}

chdir "/";
umask 0;

foreach (0 .. (POSIX::sysconf (&POSIX::_SC_OPEN_MAX) || 1024))
{ POSIX::close $_ }
open (STDIN, "</dev/null");
open (STDOUT, ">/dev/null");
open (STDERR, ">&STDOUT");

exec { $ARGV[0] } @ARGV;
