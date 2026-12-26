package Sie::QemuSoc::Msm;

use warnings;
use strict;
use Sie::QemuSoc;
use Sie::Utils;

# The SoC table in hw/qcom/soc/msm6250.
sub generate {
	my ($qemu_root, @cpus) = @_;

	my $chips = "#include \"qemu/osdep.h\"\n#include \"chip.h\"\n\n";
	$chips .= genChip($_) for @cpus;
	writeSource("$qemu_root/hw/qcom/soc/msm6250/chips.c", $chips);
}

sub genChip {
	my ($cpu_meta) = @_;
	my $cpu = $cpu_meta->{name};

	my @values = map { parseAnyInt($_) } @{socValue($cpu_meta, "sram")};
	die "Invalid .sram in $cpu.cfg" if @values % 2;
	my @sram;
	while (my ($base, $size) = splice(@values, 0, 2)) {
		push @sram, [sprintf("0x%08X,", $base), sprintf("0x%X", $size)];
	}

	my $str = "static const Msm6250ChipSram ${cpu}_sram[] = {\n";
	$str .= printTable(\@sram, "\t{ ", " },");
	$str .= "};\n\n";

	$str .= "const Msm6250Chip ${cpu}_chip = {\n";
	$str .= "\t.sram = ${cpu}_sram,\n";
	$str .= "\t.sram_count = ARRAY_SIZE(${cpu}_sram),\n";
	$str .= "};\n\n";
	return $str;
}

1;
