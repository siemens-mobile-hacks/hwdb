package Sie::QemuSoc::Pmb887x;

use warnings;
use strict;
use List::Util qw(max);
use Sie::QemuSoc;
use Sie::Utils;

# Pad control value of the pads that hardware tests read as a pulled-down manual input after reset.
my $GPIO_RESET_DEFAULT = 0xC100;

my %GPIO_DIRECTIONS = (
	I	=> "PMB887X_GPIO_DIR_IN",
	O	=> "PMB887X_GPIO_DIR_OUT",
	IO	=> "PMB887X_GPIO_DIR_IN | PMB887X_GPIO_DIR_OUT",
);

my %GPIO_PULLS = (
	""			=> "PMB887X_GPIO_PULL_NONE",
	pullup		=> "PMB887X_GPIO_PULL_UP",
	pulldown	=> "PMB887X_GPIO_PULL_DOWN",
);

my %ICACHE_SIZES = (
	"8K"	=> 8,
	"16K"	=> 16,
);

my %CPU_EXTENSIONS = (
	JAZELLE	=> "has_jazelle",
	MOVE	=> "has_move",
);

# The SoC tables in hw/ifx/soc/pmb887x.
sub generate {
	my ($qemu_root, @cpus) = @_;
	my @chips = grep { $_->{soc}->{icache} } @cpus;
	die "No PMB887x config describes a QEMU SoC" if !@chips;

	my $chips = "#include \"qemu/osdep.h\"\n#include \"chip.h\"\n\n";
	$chips .= genChip($_) for @chips;
	writeSource("$qemu_root/hw/ifx/soc/pmb887x/chips.c", $chips);
}

sub genChip {
	my ($cpu_meta) = @_;
	my $cpu = $cpu_meta->{name};
	my $str = "";

	my %wrappers = map { $_->[1] => $_->[0] } @{$cpu_meta->{soc_wiring}->{kernel} // []};
	my @order = getRealizeOrder($cpu_meta, \%wrappers, "CGU");
	my %realized = map { $_ => 1 } @order;
	for my $kernel_name (sort keys %wrappers) {
		die "$cpu.cfg: .kernel names unknown module $kernel_name" if !$cpu_meta->{modules}->{$kernel_name};
		my $wrapper = $cpu_meta->{modules}->{$wrappers{$kernel_name}};
		my $region = $wrapper->{regions}->{KERNEL};
		die "$cpu.cfg: wrapper $wrapper->{name} has no KERNEL region" if !$region;
		die "$cpu.cfg: kernel $kernel_name is not at the KERNEL region of $wrapper->{name}"
			if $cpu_meta->{modules}->{$kernel_name}->{base} != $wrapper->{base} + $region->{start};
	}

	my @modules;
	for my $name (@order) {
		my $module = $cpu_meta->{modules}->{$name};
		my $var = lc("${cpu}_$module->{name}");

		my @irqs = map { $module->{irqs}->{$_} } grep { exists $module->{irqs}->{$_} } @{$module->{irqs_needed}};
		if (@irqs) {
			$str .= "static const int ${var}_irqs[] = { ".join(", ", @irqs)." };\n\n";
		}

		my @functions;
		for my $gpio_name (getSortedKeys($cpu_meta->gpios(), 'id')) {
			my $gpio = $cpu_meta->gpios()->{$gpio_name};
			for my $alt (@{$gpio->{alt}}) {
				next if $alt->{name} !~ /:/;
				my ($alt_module_name, $line) = split(/:/, $alt->{name});
				my $alt_module = $cpu_meta->{modules}->{$alt_module_name};
				die "Unknown module $alt_module_name" if !$alt_module;
				die "GPIO line $line not found in $alt_module_name" if !grep { $_ eq $line } @{$alt_module->{gpio_lines}};
				next if $alt_module_name ne $module->{name};

				push @functions, [
					cString($line).",",
					$gpio->{id}.",",
					($alt->{id} - 1).",",
					$GPIO_DIRECTIONS{$alt->{flags}}.",",
					$GPIO_PULLS{$alt_module->{gpio_line_pulls}->{$line} // ""},
				];
			}
		}
		if (@functions) {
			$str .= "static const Pmb887xChipGpioFunction ${var}_gpios[] = {\n";
			$str .= printTable(\@functions, "\t{ ", " },");
			$str .= "};\n\n";
		}

		my @dma;
		for my $dma (@{$cpu_meta->{dma}->{$module->{name}} // []}) {
			push @dma, [cString($dma->{channel}).",", $dma->{request}.",", $dma->{sel}];
		}
		if (@dma) {
			$str .= "static const Pmb887xChipDma ${var}_dma[] = {\n";
			$str .= printTable(\@dma, "\t{ ", " },");
			$str .= "};\n\n";
		}

		push @modules, [
			cString($module->{name}).",",
			cString($module->{qemu}).",",
			sprintf("0x%08X,", $module->{type} eq 'IP' ? 0 : $module->{id}),
			sprintf("0x%08X,", $module->{base}),
			cString($module->{clock}).",",
			cString($module->{bus}).",",
			cString($wrappers{$name}).",",
			@irqs ? "${var}_irqs," : "NULL,",
			@irqs ? "ARRAY_SIZE(${var}_irqs)," : "0,",
			@functions ? "${var}_gpios," : "NULL,",
			@functions ? "ARRAY_SIZE(${var}_gpios)," : "0,",
			@dma ? "${var}_dma," : "NULL,",
			@dma ? "ARRAY_SIZE(${var}_dma)" : "0",
		];
	}
	$str .= "static const Pmb887xChipModule ${cpu}_modules[] = {\n";
	$str .= printTable(\@modules, "\t{ ", " },");
	$str .= "};\n\n";

	my @pads;
	for my $gpio_name (getSortedKeys($cpu_meta->gpios(), 'id')) {
		my $gpio = $cpu_meta->gpios()->{$gpio_name};
		die "$cpu.cfg: GPIO ids must be contiguous from 0" if $gpio->{id} != @pads;
		push @pads, [cString($gpio_name).",", sprintf("0x%04X", $gpio->{reset} // $GPIO_RESET_DEFAULT)];
	}
	$str .= "static const Pmb887xChipPad ${cpu}_pads[] = {\n";
	$str .= printTable(\@pads, "\t{ ", " },");
	$str .= "};\n\n";

	my @dedicated_pins;
	for my $pin_name (sort keys %{$cpu_meta->dedicatedPins()}) {
		my ($module_name, $line) = split(/:/, $cpu_meta->dedicatedPins()->{$pin_name});
		my $module = $cpu_meta->{modules}->{$module_name};
		die "Unknown module $module_name for pin $pin_name" if !$module;
		die "GPIO line $line not found in $module_name" if !grep { $_ eq $line } @{$module->{gpio_lines}};
		push @dedicated_pins, [cString($pin_name).",", cString($module_name).",", cString($line)];
	}
	$str .= "static const Pmb887xChipDedicatedPin ${cpu}_dedicated_pins[] = {\n";
	$str .= printTable(\@dedicated_pins, "\t{ ", " },");
	$str .= "};\n\n";

	my %irq_names;
	for my $module (values %{$cpu_meta->{modules}}) {
		for my $irq_name (keys %{$module->{irqs}}) {
			$irq_names{$module->{irqs}->{$irq_name}} = $module->{name}.($irq_name ? "_$irq_name" : "");
		}
	}
	my $irq_count = max(keys %irq_names) + 1;
	$str .= "static const char *const ${cpu}_irq_names[] = {\n";
	$str .= join("", map { "\t".cString($irq_names{$_}).",\n" } 0..($irq_count - 1));
	$str .= "};\n\n";

	my @properties = getProperties($cpu_meta, \%realized);
	if (@properties) {
		$str .= "static const Pmb887xChipProperty ${cpu}_properties[] = {\n";
		$str .= printTable(\@properties, "\t{ ", " },");
		$str .= "};\n\n";
	}

	my @wires = getWires($cpu_meta, \%realized, "PMB887X_CHIP_");
	$str .= "static const Pmb887xChipWire ${cpu}_wires[] = {\n";
	$str .= printTable(\@wires, "\t{ ", " },");
	$str .= "};\n\n";

	my @mmio;
	for my $mmio (@{$cpu_meta->{soc_wiring}->{mmio} // []}) {
		die "Invalid .mmio in $cpu.cfg: @$mmio" if @$mmio != 3 || !$realized{$mmio->[0]};
		push @mmio, [cString($mmio->[0]).",", parseAnyInt($mmio->[1]).",", sprintf("0x%08X", parseAnyInt($mmio->[2]))];
	}
	if (@mmio) {
		$str .= "static const Pmb887xChipMmio ${cpu}_mmio[] = {\n";
		$str .= printTable(\@mmio, "\t{ ", " },");
		$str .= "};\n\n";
	}

	my $icache = $ICACHE_SIZES{socValue($cpu_meta, "icache", 1)->[0]};
	die "Invalid .icache in $cpu.cfg" if !$icache;
	my ($sram_base, $sram_size) = map { parseAnyInt($_) } @{socValue($cpu_meta, "sram", 2)};
	my ($mirror_start, $mirror_end, $mirror_step) = map { parseAnyInt($_) } @{socValue($cpu_meta, "sram_mirrors", 3)};
	my @uid = map { parseAnyInt($_) } @{socValue($cpu_meta, "default_uid", 3)};

	$str .= "const Pmb887xChip ${cpu}_chip = {\n";
	$str .= sprintf("\t.icache_kb = %d,\n", $icache);
	for my $extension (@{$cpu_meta->{soc}->{cpu_extensions} // []}) {
		my $field = $CPU_EXTENSIONS{$extension} or die "Invalid .cpu_extensions in $cpu.cfg: $extension";
		$str .= "\t.$field = true,\n";
	}
	$str .= sprintf("\t.chip_id = 0x%04X,\n", parseAnyInt(socValue($cpu_meta, "chip_id", 1)->[0]));
	$str .= sprintf("\t.default_revision = 0x%02X,\n", parseAnyInt(socValue($cpu_meta, "default_rev", 1)->[0]));
	$str .= sprintf("\t.default_uid = { 0x%08X, 0x%08X, 0x%08X },\n", @uid);
	$str .= sprintf("\t.sram_base = 0x%08X,\n", $sram_base);
	$str .= sprintf("\t.sram_size = 0x%X,\n", $sram_size);
	$str .= sprintf("\t.sram_mirrors_start = 0x%08X,\n", $mirror_start);
	$str .= sprintf("\t.sram_mirrors_end = 0x%08X,\n", $mirror_end);
	$str .= sprintf("\t.sram_mirrors_step = 0x%X,\n", $mirror_step);
	$str .= sprintf("\t.brom_base = 0x%08X,\n", parseAnyInt(socValue($cpu_meta, "brom", 1)->[0]));
	die "Missing DSP ROM version in $cpu.cfg" if !defined($cpu_meta->dspRomVersion());
	$str .= sprintf("\t.dsp_hardware_version = 0x%04X,\n", $cpu_meta->dspHardwareVersion());
	$str .= sprintf("\t.dsp_rom_version = 0x%04X,\n", $cpu_meta->dspRomVersion());
	$str .= "\t.modules = ${cpu}_modules,\n";
	$str .= "\t.modules_count = ARRAY_SIZE(${cpu}_modules),\n";
	$str .= "\t.pads = ${cpu}_pads,\n";
	$str .= "\t.pads_count = ARRAY_SIZE(${cpu}_pads),\n";
	$str .= "\t.dedicated_pins = ${cpu}_dedicated_pins,\n";
	$str .= "\t.dedicated_pins_count = ARRAY_SIZE(${cpu}_dedicated_pins),\n";
	$str .= "\t.irq_names = ${cpu}_irq_names,\n";
	$str .= "\t.irq_names_count = ARRAY_SIZE(${cpu}_irq_names),\n";
	$str .= "\t.properties = ".(@properties ? "${cpu}_properties" : "NULL").",\n";
	$str .= "\t.properties_count = ".(@properties ? "ARRAY_SIZE(${cpu}_properties)" : "0").",\n";
	$str .= "\t.wires = ${cpu}_wires,\n";
	$str .= "\t.wires_count = ARRAY_SIZE(${cpu}_wires),\n";
	$str .= "\t.mmio = ".(@mmio ? "${cpu}_mmio" : "NULL").",\n";
	$str .= "\t.mmio_count = ".(@mmio ? "ARRAY_SIZE(${cpu}_mmio)" : "0").",\n";
	$str .= "};\n\n";
	return $str;
}

1;
