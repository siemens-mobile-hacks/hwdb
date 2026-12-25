package Sie::QemuSoc::C166;

use warnings;
use strict;
use Sie::QemuSoc;
use Sie::Utils;

# The SoC tables in hw/ifx16/soc.
sub generate {
	my ($qemu_root, @cpus) = @_;

	my $chips = "#include \"qemu/osdep.h\"\n#include \"chip.h\"\n\n";
	$chips .= genChip($_) for sort { $a->{name} cmp $b->{name} } @cpus;
	writeSource("$qemu_root/hw/ifx16/soc/chips.c", $chips);
}

sub genChip {
	my ($cpu_meta) = @_;
	my $cpu = $cpu_meta->{name};
	my $str = "";

	my @modules;
	for my $name (sort keys %{$cpu_meta->{modules}}) {
		my $module = $cpu_meta->{modules}->{$name};
		my $var = lc("${cpu}_${name}");
		my @mmio = getRegisters($cpu_meta, $module);
		my @irqs = map { $module->{irqs}->{$_} } grep { exists $module->{irqs}->{$_} } @{$module->{irqs_needed}};

		$str .= "static const C166ChipMmio ${var}_mmio[] = {\n";
		$str .= printTable(\@mmio, "\t{ ", " },");
		$str .= "};\n\n";
		$str .= "static const int ${var}_irqs[] = { ".join(", ", @irqs)." };\n\n" if @irqs;
		push @modules, [
			cString($name).",",
			cString($module->{qemu}).",",
			cString($module->{clock}).",",
			"${var}_mmio,",
			"ARRAY_SIZE(${var}_mmio),",
			@irqs ? "${var}_irqs," : "NULL,",
			@irqs ? "ARRAY_SIZE(${var}_irqs)" : "0",
		];
	}

	$str .= "static const C166ChipModule ${cpu}_modules[] = {\n";
	$str .= printTable(\@modules, "\t{ ", " },");
	$str .= "};\n\n";
	$str .= "const C166Chip ${cpu}_chip = {\n";
	$str .= "\t.modules = ${cpu}_modules,\n";
	$str .= "\t.modules_count = ARRAY_SIZE(${cpu}_modules),\n";
	$str .= "};\n\n";
	return $str;
}

# A module without a base address has its registers placed one by one with .mmio.
# The address "-" removes a register that the chip does not have.
sub getRegisters {
	my ($cpu_meta, $module) = @_;
	my $name = $module->{name};
	my %offsets = map { $_->{name} => $_->{start} } values %{$module->{regions}};
	for my $reg (values %{$module->{regs}}) {
		if ($reg->{start} == $reg->{end}) {
			$offsets{$reg->{name}} = $reg->{start};
			next;
		}
		my $count = ($reg->{end} - $reg->{start}) / $reg->{step} + 1;
		$offsets{"$reg->{name}$_"} = $reg->{start} + $_ * $reg->{step} for 0..$count - 1;
	}

	my %addresses;
	if (defined($module->{base})) {
		%addresses = map { $_ => $module->{base} + $offsets{$_} } keys %offsets;
	}
	for my $mmio (grep { $_->[0] eq $name } @{$cpu_meta->{soc_wiring}->{mmio} // []}) {
		my (undef, $reg_name, $address) = @$mmio;
		die "Invalid .mmio in $cpu_meta->{name}.cfg: @$mmio" if !defined($address) || !exists $offsets{$reg_name};
		if ($address eq "-") {
			delete $addresses{$reg_name};
		} else {
			$addresses{$reg_name} = parseAnyInt($address);
		}
	}
	die "No registers of $name are placed in $cpu_meta->{name}.cfg" if !%addresses;

	return map { [sprintf("0x%04X,", $offsets{$_}), sprintf("0x%04X", $addresses{$_})] }
		sort { $addresses{$a} <=> $addresses{$b} } keys %addresses;
}

1;
