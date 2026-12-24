#!/usr/bin/env perl
use strict;
use warnings;

my $version = shift @ARGV;
my $description = join(' ', @ARGV);

if (!defined $version || $description eq '' || $version eq '-h' || $version eq '--help') {
    die "Usage: $0 <version> <description>\n  e.g. $0 3.0.15 \"Fixed bug in DBP fetching\"\n";
}

if ($version !~ /^\d+(?:\.\d+)+$/) {
    die "Invalid version number '$version' (expected something like 3.0.15)\n";
}
$description =~ s/^\s+|\s+$//g;
if ($description eq '') {
    die "Description must not be empty\n";
}
$description =~ s/[\r\n]+/ /g;

sub run {
    my (@cmd) = @_;
    print "+ @cmd\n";
    system(@cmd) == 0 or die "Command failed: @cmd\n";
}

sub slurp {
    my ($file) = @_;
    open(my $fh, '<:raw', $file) or die "Cannot read $file: $!\n";
    local $/;
    my $content = <$fh>;
    close($fh);
    return $content;
}

sub spew {
    my ($file, $content) = @_;
    open(my $fh, '>:raw', $file) or die "Cannot write $file: $!\n";
    print {$fh} $content;
    close($fh) or die "Cannot close $file: $!\n";
}

sub replace_once {
    my ($file, $content, $pattern, $replacement, $what) = @_;
    my $count = 0;
    $content =~ s/$pattern/ do { ++$count; $replacement->($1, $2) } /e;
    die "Could not find unique $what in $file (matched $count times)\n" unless $count == 1;
    return $content;
}

# Work from the git repository root.
my $repo_root = `git rev-parse --show-toplevel 2>/dev/null`;
chomp $repo_root;
die "Not inside a git repository\n" if !$repo_root;
chdir $repo_root or die "Cannot chdir to $repo_root: $!\n";

# Require a clean working tree.
my $status = '';
open(my $status_fh, '-|', 'git', 'status', '--porcelain') or die "Cannot run git status: $!\n";
while (my $line = <$status_fh>) { $status .= $line; }
close($status_fh);
if ($status ne '') {
    die "Git working tree is not clean. Commit or stash changes first:\n$status";
}

my $php_file  = 'bible-reading-plans.php';
my $txt_file  = 'readme.txt';
my $md_file   = 'README.md';
my $svn_dir   = "$ENV{HOME}/src/svn/bible-reading-plans";
my $svn_trunk = "$svn_dir/trunk";
my $svn_tag   = "$svn_dir/tags/$version";

for my $file ($php_file, $txt_file, $md_file) {
    die "Missing file: $file\n" unless -f $file;
}
die "SVN directory not found: $svn_dir\n" unless -d "$svn_dir/.svn";

# Determine the current version from the plugin header.
my $php = slurp($php_file);
my ($old_version) = $php =~ /^\s*\*\s*\@version[ \t]+(\S+)/m;
die "Could not find \@version in $php_file\n" unless defined $old_version;

if ($old_version eq $version) {
    die "Version is already $version\n";
}

# Make sure the git and SVN tags do not already exist.
{
    my $rc = system('git', 'rev-parse', '-q', '--verify', "refs/tags/$version");
    die "Git tag $version already exists\n" if $rc == 0;
}
die "SVN tag directory already exists: $svn_tag\n" if -e $svn_tag;

print "Releasing $old_version -> $version\n";

# 1. Update version numbers.

$php = replace_once(
    $php_file, $php,
    qr/^(\s*\*\s*\@version[ \t]+)\Q$old_version\E([ \t]*\r?)$/m,
    sub { "$_[0]$version$_[1]" },
    '\@version line',
);
$php = replace_once(
    $php_file, $php,
    qr/^(\s*\*\s*Version:[ \t]+)\Q$old_version\E([ \t]*\r?)$/m,
    sub { "$_[0]$version$_[1]" },
    'Version: line',
);

my $txt = slurp($txt_file);
$txt = replace_once(
    $txt_file, $txt,
    qr/^(Stable tag:[ \t]+)\Q$old_version\E([ \t]*\r?)$/m,
    sub { "$_[0]$version$_[1]" },
    'Stable tag line',
);

my $md = slurp($md_file);
$md = replace_once(
    $md_file, $md,
    qr/^(Stable branch:[ \t]+)\Q$old_version\E([ \t]*\r?)$/m,
    sub { "$_[0]$version$_[1]" },
    'Stable branch line',
);

# 2. Add the upgrade notice entries, preserving each file's line endings.

my $txt_nl = ($txt =~ /\r\n/) ? "\r\n" : "\n";
my $txt_notice = '= ' . $version . $txt_nl . $txt_nl . $description . $txt_nl . $txt_nl;
$txt = replace_once(
    $txt_file, $txt,
    qr/(== Upgrade Notice ==\r?\n\r?\n)/,
    sub { "$_[0]$txt_notice" },
    'Upgrade Notice section',
);
{
    my $count = () = $txt =~ /^= \Q$version\E[ \t]*\r?$/mg;
    die "Expected one $version section in $txt_file, found $count\n" unless $count == 1;
}

my $md_nl = ($md =~ /\r\n/) ? "\r\n" : "\n";
my $md_notice = '## ' . $version . $md_nl . $md_nl . $description . $md_nl . $md_nl;
$md = replace_once(
    $md_file, $md,
    qr/(## Upgrade Notice\r?\n\r?\n)/,
    sub { "$_[0]$md_notice" },
    'Upgrade Notice section',
);
{
    my $count = () = $md =~ /^## \Q$version\E[ \t]*\r?$/mg;
    die "Expected one $version section in $md_file, found $count\n" unless $count == 1;
}

spew($php_file, $php);
spew($txt_file, $txt);
spew($md_file, $md);

# 3. Commit the version/readme changes and tag them.

my $message = "version $version - $description";
run('git', 'add', $php_file, $txt_file, $md_file);
run('git', 'commit', '-m', $message);
run('git', 'tag', $version);

# 4. Update SVN trunk and create the tag.

run('svn', 'update', $svn_dir);

# Copy the same set of files as the Makefile's `svn` target.
my @svn_items = ((sort glob('*.php')), qw(css images includes js languages LICENSE README.md readme.txt));
for my $item (@svn_items) {
    die "Missing item for SVN copy: $item\n" unless -e $item;
}
run('cp', '-r', @svn_items, $svn_trunk);
run('svn', 'add', '--force', $svn_trunk);
run('svn', 'commit', $svn_trunk, '-m', $message);

run('svn', 'cp', $svn_trunk, $svn_tag);
run('svn', 'commit', $svn_tag, '-m', $message);

# 5. Push the git commit and tag.

run('git', 'push', 'origin', 'HEAD');
run('git', 'push', 'origin', "refs/tags/$version");

print "Released version $version\n";
