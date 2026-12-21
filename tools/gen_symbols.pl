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
	my %cpus_with_boards;

	my @boards = glob(dirname(__FILE__).'/../board/*.toml');
	for my $file (@boards) {
		my $name = basename($file);
		$name =~ s/^(siemens|generic)-|\.toml$//g;
		$name = uc($name);
		my $board = basename($file);
		$board =~ s/\.toml$//g;

		my $cpu_meta = Sie::BoardMetadata->new($board)->cpu();
		$cpus_with_boards{$cpu_meta->{name}} = 1;
		push @$index_data, writeSymbols($out_dir, $name, $cpu_meta);
	}

	# A SoC without a board in board/ (for example one the emulator does not run) gets symbols of its own.
	for my $cpu (sort @{Sie::CpuMetadata::getCpus()}) {
		next if $cpus_with_boards{$cpu};
		push @$index_data, writeSymbols($out_dir, uc($cpu), Sie::CpuMetadata->new($cpu));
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
	
	my $last_reg_offset = max(map { $_->{end} } values %{$module->{regs}});
	return "" if !defined $last_reg_offset;

	my $step = $module->{access} / 8;
	my $type = { 1 => "unsigned char", 2 => "unsigned short", 4 => "unsigned int" }->{$step};
	my $symbols = [];
	for (my $i = 0; $i <= $last_reg_offset; $i += $step) {
		if ($gen_idc) {
			push @$symbols, sprintf("\tMakeName(0x%08X, \"%s_%02X\"); SetType(0x%08X, \"volatile %s\");", $module->{base} + $i, $module->{name}, $i, $module->{base} + $i, $type);
		} else {
			push @$symbols, sprintf("D\t%08X\t%s_%02X\t%s", $module->{base} + $i, $module->{name}, $i, $type);
		}
	}
	
	for my $reg_name (getSortedKeys($module->{regs}, 'start')) {
		my $reg = $module->{regs}->{$reg_name};
		
		if ($reg->{start} != $reg->{end}) {
			my $index = 0;
			for (my $i = $reg->{start}; $i <= $reg->{end}; $i += $reg->{step}) {
				my $reg_name = sprintf("%s_%s%d", $module->{name}, $reg->{name}, $index);
				$reg_name = $alt_names->{$i} if (exists $alt_names->{$i});
				if ($gen_idc) {
					$symbols->[$i / $step] = sprintf("\tMakeName(0x%08X, \"%s\"); SetType(0x%08X, \"volatile %s\");", $module->{base} + $i, $reg_name, $module->{base} + $i, $type);
				} else {
					$symbols->[$i / $step] = sprintf("D\t%08X\t%s\t%s", $module->{base} + $i, $reg_name, $type);
				}
				$index++;
			}
		} else {
			if ($gen_idc) {
				$symbols->[$reg->{start} / $step] = sprintf("\tMakeName(0x%08X, \"%s_%s\"); SetType(0x%08X, \"volatile %s\");", $module->{base} + $reg->{start}, $module->{name}, $reg->{name}, $module->{base} + $reg->{start}, $type);
			} else {
				$symbols->[$reg->{start} / $step] = sprintf("D\t%08X\t%s_%s\t%s", $module->{base} + $reg->{start}, $module->{name}, $reg->{name}, $type);
			}
		}
	}
	
	return join("\n", @$symbols)."\n";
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
