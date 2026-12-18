use strict;
use warnings;
use Test::More;
use File::Temp qw(tempfile);

# Run ddclient::main() end to end without sleeping, forking, or exiting the test process: sleep()
# and exit() die with a marker that run_main() catches, and rand() returns 0 so that jitter does
# not change the observed daemon interval.
my @sleep_calls;
BEGIN {
    no warnings 'redefine';
    *CORE::GLOBAL::rand  = sub { return 0; };
    *CORE::GLOBAL::sleep = sub { push(@sleep_calls, $_[0]); die("__TEST_SLEEP__\n"); };
    *CORE::GLOBAL::exit  = sub { die(sprintf("__TEST_EXIT__ %s\n", $_[0] // 0)); };
}

eval { require 'ddclient'; } or BAIL_OUT($@);

my %initial_opt = %ddclient::opt;

sub tempfile_with {
    my ($content) = @_;
    my ($fh, $path) = tempfile(UNLINK => 1);
    print($fh $content);
    close($fh);
    chmod(0600, $path);
    return $path;
}

sub run_main {
    my ($conf, @args) = @_;
    %ddclient::opt = %initial_opt;
    %ddclient::globals = ();
    %ddclient::config = ();
    @sleep_calls = ();
    local $0 = $0;
    local @ARGV = ('--foreground', '--file=' . tempfile_with($conf),
                   '--cache=' . tempfile_with(''), @args);
    eval { ddclient::main(); };
    my $err = $@;
    my ($interval) = $0 =~ /sleeping for\s+(\d+)\s+seconds/;
    return {
        exited   => $err =~ /^__TEST_EXIT__/ ? 1 : 0,
        slept    => $err =~ /^__TEST_SLEEP__/ ? 1 : 0,
        interval => $interval,
        err      => $err,
    };
}

subtest('check_value() exempts 0 from the daemon minimum' => sub {
    my $def = $ddclient::cfgvars{'global-defaults'}{'daemon'};
    for my $tc (['0', 0], ['0s', 0], ['30', 60], ['60', 60], ['5m', 300]) {
        my ($input, $want) = @$tc;
        is(ddclient::check_value($input, $def), $want, "daemon=$input normalizes to $want");
    }
});

subtest('check_value() still raises 0 to the minimum of other delay variables' => sub {
    my $def = ddclient::setv(ddclient::T_DELAY(), 0, undef, ddclient::interval('5m'));
    is(ddclient::check_value('0', $def), 300, "0 is raised to the minimum");
});

my @test_cases = (
    {
        desc => 'no daemon setting runs one update cycle and exits',
        conf => '',
        args => [],
    },
    {
        desc => '--daemon=0 overrides daemon=300 from the config file',
        conf => "daemon=300\n",
        args => ['--daemon=0'],
    },
    {
        desc => '--daemon=0s also disables daemon mode',
        conf => "daemon=300\n",
        args => ['--daemon=0s'],
    },
    {
        desc => 'daemon=0 in the config file disables daemon mode',
        conf => "daemon=0\n",
        args => [],
    },
    {
        desc => 'daemon=300 from the config file runs as a daemon',
        conf => "daemon=300\n",
        args => [],
        want_interval => 300,
    },
    {
        desc => '--daemon=30 is raised to the 60 second minimum',
        conf => '',
        args => ['--daemon=30'],
        want_interval => 60,
    },
);

for my $tc (@test_cases) {
    subtest($tc->{desc} => sub {
        my $got = run_main($tc->{conf}, @{$tc->{args}});
        if (defined($tc->{want_interval})) {
            ok($got->{slept}, 'reached the daemon sleep') or diag($got->{err});
            is($got->{interval}, $tc->{want_interval}, 'daemon interval');
        } else {
            ok($got->{exited}, 'exited after one update cycle') or diag($got->{err});
            is(scalar(@sleep_calls), 0, 'did not sleep');
        }
    });
}

done_testing();
