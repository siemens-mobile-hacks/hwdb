#!/usr/bin/env perl
use warnings;
use strict;
use File::Basename;
use lib dirname(__FILE__).'/lib';
use Data::Dumper;
use JSON::PP;
use File::Slurp;
use List::Util qw(min max);
use Sie::CpuMetadata;
use Sie::BoardMetadata;
use Sie::Utils;

if ($ARGV[0] && $ARGV[0] eq "gen_all") {
	my $out_dir = $ARGV[1];
	my $index_data = [];

	my %cpus = map { $_ => 1 } @{Sie::CpuMetadata::getCpus()};

	for my $cpu (sort keys %cpus) {
		push @$index_data, writeSymbols($out_dir, uc($cpu), Sie::CpuMetadata->new($cpu));
	}

	for my $file (sort glob(dirname(__FILE__).'/../board/*.toml')) {
		my $board = basename($file, '.toml');
		my $name = $board =~ s/^siemens-//r;
		$name = $board if $cpus{$name};

		my $entry = writeSymbols($out_dir, uc($name), Sie::BoardMetadata->new($board)->cpu());
		$entry->{board} = $board;
		push @$index_data, $entry;
	}
	write_file("$out_dir/index.json", JSON::PP->new->encode($index_data));
} else {
	my $board = $ENV{BOARD} || "siemens-el71";
	my $gen_idc = $ARGV[0] || 0;

	my $board_meta = Sie::BoardMetadata->new($board);

	if ($gen_idc) {
		print "#include <idc.idc>\nstatic main() {\n";
	}

	my $cpu_meta = $board_meta->cpu();
	for my $id (@{$cpu_meta->getModuleNames()}) {
		my $module = $cpu_meta->{modules}->{$id};
		print genModuleSymbols($cpu_meta, $module, $gen_idc);
	}

	if ($gen_idc) {
		print "}\n";
	}
}

sub genModuleSymbols {
	my ($cpu_meta, $module, $gen_idc) = @_;
	
	my $alt_names = {};
	if ($module->{name} eq "GPIO") {
		for my $gpio_name (keys %{$cpu_meta->gpios()}) {
			my $gpio = $cpu_meta->gpios()->{$gpio_name};
			my $gpio_addr = $module->{regs}->{PIN}->{start} + ($gpio->{id} * $module->{regs}->{PIN}->{step});
			$alt_names->{$gpio_addr} = "GPIO_PIN".$gpio->{id}."_".($gpio->{alias} ? $gpio->{name}."_".$gpio->{alias} : $gpio->{name});
		}
	}
	
	my $placement = $cpu_meta->getPlacement($module);
	my $last_reg_offset = max(map { $_->{end} } values %{$module->{regs}});
	return "" if !defined $last_reg_offset;

	my $step = $module->{access} / 8;
	my $type = { 1 => "unsigned char", 2 => "unsigned short", 4 => "unsigned int" }->{$step};
	my %names;
	# At the base 0 the offsets are data addresses of the whole address space, the gaps belong to other modules.
	if ($module->{base}) {
		for (my $i = 0; $i <= $last_reg_offset; $i += $step) {
			$names{$module->{base} + $i} = sprintf("%s_%02X", $module->{name}, $i);
		}
	}
	for my $place (grep { $_->{reg} } @$placement) {
		my $reg_name = $module->{name}."_".$place->{name};
		$reg_name = $alt_names->{$place->{offset}} if $place->{reg}->{step} && exists $alt_names->{$place->{offset}};
		$names{$place->{address}} = $reg_name;
	}

	my $str = "";
	for my $address (sort { $a <=> $b } keys %names) {
		if ($gen_idc) {
			$str .= sprintf("\tMakeName(0x%08X, \"%s\"); SetType(0x%08X, \"volatile %s\");\n", $address, $names{$address}, $address, $type);
		} else {
			$str .= sprintf("D\t%08X\t%s\t%s\n", $address, $names{$address}, $type);
		}
	}
	return $str;
}

sub writeSymbols {
	my ($out_dir, $name, $cpu_meta) = @_;
	my $idc_data = "#include <idc.idc>\nstatic main() {\n";
	my $txt_data = "";

	for my $id (@{$cpu_meta->getModuleNames()}) {
		my $module = $cpu_meta->{modules}->{$id};
		$txt_data .= genModuleSymbols($cpu_meta, $module, 0);
		$idc_data .= genModuleSymbols($cpu_meta, $module, 1);
	}
	$idc_data .= "}\n";

	write_file("$out_dir/cpu-$name.idc", $idc_data);
	write_file("$out_dir/cpu-$name.txt", $txt_data);
	return {
		"name"		=> $name,
		"ida"		=> "cpu-$name.idc",
		"ghidra"	=> "cpu-$name.txt",
		"cpu"		=> $cpu_meta->{name},
	};
}
