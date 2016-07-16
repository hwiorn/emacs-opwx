#!/usr/bin/env perl
use strict;
use warnings;

my @desktops = glob "~/.local/share/applications/*.desktop /usr/local/share/applications/*.desktop /usr/share/applications/*.desktop";
foreach my $desktop (@desktops) {
    parse($desktop);
}

sub print_info {
    my ($name, $subname, $version, $path, @mime) = @_;
    if($name && $path) {
        @mime = ("x") if(not @mime);
        print "$_,$name,$subname,$version,$path\n" for (@mime);
    }
}

sub parse {
    my ($name, $version, $subname, $path, @mimes);

    open my $f, "<", $_[0];
    while(<$f>) {
        if(/^\[(.+)\]/) {
            print_info($name, $subname, $version, $path, @mimes);
            ($name, $version) = ("", "") if($1 eq "Desktop Entry");
            ($subname, $path, @mimes) = ("", "", ());
        }

        $name ? $subname : $name = $1 if(/^Name.*?=(.+)$/);
        $version = $1 if(/^Version=(.+)$/);
        $path = $1 if(/^Exec=(.+)$/);
        @mimes = split/;/, $1 if(/^MimeType=(.+)$/);
    }
    close $f;

    print_info($name, $subname, $version, $path, @mimes);
}
