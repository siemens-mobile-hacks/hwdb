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
		next if !$module->{qemu};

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

sub getRegisters {
	my ($cpu_meta, $module) = @_;
	my $placement = $cpu_meta->getPlacement($module);
	die "No registers of $module->{name} are placed in $cpu_meta->{name}.cfg" if !@$placement;
	return map { [sprintf("0x%04X,", $_->{offset}), sprintf("0x%04X", $_->{address})] } @$placement;
}

1;
