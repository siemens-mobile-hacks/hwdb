#!/usr/bin/env perl
use warnings;
use strict;
use File::Basename;
use lib dirname(__FILE__).'/lib';
use Sie::CpuMetadata;
use Sie::QemuDsp::IfxTeak;
use Sie::QemuSoc::C166;
use Sie::QemuSoc::Msm;
use Sie::QemuSoc::Omap;
use Sie::QemuSoc::Pmb887x;

# The QEMU table generators of each soc/<family> and dsp/<family> directory.
my %SOC_GENERATORS = (
	c166	=> \&Sie::QemuSoc::C166::generate,
	msm		=> \&Sie::QemuSoc::Msm::generate,
	omap	=> \&Sie::QemuSoc::Omap::generate,
	pmb887x	=> \&Sie::QemuSoc::Pmb887x::generate,
);
my %DSP_GENERATORS = (
	"ifx-teak"	=> \&Sie::QemuDsp::IfxTeak::generate,
);

die "Usage: $0 QEMU_ROOT\n" if @ARGV != 1;
my ($qemu_root) = @ARGV;

my %soc_family_cpus;
my %dsp_family_cpus;
for my $cpu (@{Sie::CpuMetadata::getCpus()}) {
	my $cpu_meta = Sie::CpuMetadata->new($cpu);
	push @{$soc_family_cpus{$cpu_meta->{family}}}, $cpu_meta;
	push @{$dsp_family_cpus{$cpu_meta->{dsp_family}}}, $cpu_meta if $cpu_meta->{dsp_family};
}

for my $family (sort keys %SOC_GENERATORS) {
	$SOC_GENERATORS{$family}->($qemu_root, @{$soc_family_cpus{$family} // []});
}
for my $family (sort keys %DSP_GENERATORS) {
	$DSP_GENERATORS{$family}->($qemu_root, @{$dsp_family_cpus{$family} // []});
}
