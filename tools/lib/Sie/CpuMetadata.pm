package Sie::CpuMetadata;

use warnings;
use strict;
use File::Basename;
use Data::Dumper;
use Storable qw(dclone);
use List::Util qw(min max);
use Sie::Utils;

my %warned_unmapped_balls;
my $COMMON_REGS_PATH = 'ip/ifx/common_regs.cfg';
my $DSP_IP_PATH = 'ip/ifx-dsp';

sub new {
	my ($class, $cpu) = @_;
	
	my $self = bless {
		modules => {},
		dsp_memory => [],
		dsp_modules => {},
		gpios => {},
		pinouts => {},
		dedicated_pins => {},
		pads => [],
		pad_signals => {},
		dma => {},
		monitor_signals => [],
		soc => {},
		soc_wiring => {},
		dsp_wiring => {},
	} => $class;
	
	$self->{common} = $self->loadCommonRegs();
	
	$self->loadCPU($cpu);
	
	return $self;
}

sub gpios {
	my ($self) = @_;
	return $self->{gpios};
}

sub dedicatedPins {
	my ($self) = @_;
	return $self->{dedicated_pins};
}

sub pads {
	my ($self) = @_;
	return $self->{pads};
}

sub padSignals {
	my ($self) = @_;
	return $self->{pad_signals};
}

sub dspMemory {
	my ($self) = @_;
	return $self->{dsp_memory};
}

sub dspModules {
	my ($self) = @_;
	return $self->{dsp_modules};
}

sub dspRomVersion {
	my ($self) = @_;
	return $self->{dsp_rom_version};
}

sub dspHardwareVersion {
	my ($self) = @_;
	return $self->{dsp_hardware_version};
}

sub monitorSignals {
	my ($self) = @_;
	return $self->{monitor_signals};
}

# SoC descriptions are soc/<family>/<chip>.cfg; the file name is the chip name.
sub getCpuFiles {
	return glob(getDataDir().'/soc/*/*.cfg');
}

sub getCpus {
	return [sort { $b cmp $a } map { basename($_, '.cfg') } getCpuFiles()];
}

sub setGpios {
	my ($self, $gpio_map) = @_;
	
	for my $gpio_cpu (keys %$gpio_map) {
		my $gpio_board = $gpio_map->{$gpio_cpu};
		
		next if $gpio_board eq $gpio_cpu;
		
		if (exists $self->{gpios}->{$gpio_cpu}) {
			$self->{gpios}->{$gpio_cpu}->{alias} = $gpio_board->{name};
			$self->{gpios}->{$gpio_cpu}->{mode} = $gpio_board->{mode};
			$self->{gpios}->{$gpio_cpu}->{value} = $gpio_board->{value};
		}
	}
}

# The registers and regions of a module that the SoC has, by name; an indexed register has one entry per element.
# They sit at the base address of the module.
# .register places one register, or all elements of an indexed register one after another.
# The address "-" removes them.
sub getPlacement {
	my ($self, $module) = @_;
	my %places;

	my $add = sub {
		my ($name, $offset, %source) = @_;
		die "$module->{name}: $name is defined twice" if exists $places{$name};
		$places{$name} = { name => $name, offset => $offset, %source };
		$places{$name}->{address} = $module->{base} + $offset if defined($module->{base});
	};
	$add->($_->{name}, $_->{start}, region => $_) for values %{$module->{regions}};
	for my $reg (values %{$module->{regs}}) {
		if ($reg->{start} == $reg->{end}) {
			$add->($reg->{name}, $reg->{start}, reg => $reg);
			next;
		}
		my $index = 0;
		for (my $offset = $reg->{start}; $offset <= $reg->{end}; $offset += $reg->{step}) {
			$add->($reg->{name}.$index++, $offset, reg => $reg);
		}
	}

	for my $register (grep { $_->[0] eq $module->{name} } @{$self->{soc_wiring}->{register} // []}) {
		my (undef, $name, $address) = @$register;
		my $reg = $module->{regs}->{$name};
		my @elements = $reg && $reg->{step} ? map { $places{$name.$_} } 0 .. ($reg->{end} - $reg->{start}) / $reg->{step} : $places{$name};
		die "Invalid .register in $self->{name}.cfg: @$register" if !defined($address) || !$elements[0];
		for my $index (0 .. $#elements) {
			$elements[$index]->{address} = $address eq "-" ? undef : parseAnyInt($address) + $index * $module->{access} / 8;
		}
	}
	my @present = grep { defined($_->{address}) } values %places;
	return [sort { $a->{address} <=> $b->{address} || $a->{name} cmp $b->{name} } @present];
}

sub buildRegIndex {
	my ($self) = @_;
	
	$self->{id2irq} = {};
	$self->{addr2reg} = {};
	$self->{regions} = [];
	my %owners;
	
	for my $id (@{$self->getModuleNames()}) {
		my $module = $self->{modules}->{$id};
		my $placement = $self->getPlacement($module);
		next if !@$placement && !defined($module->{base});

		my $alt_names = {};
		if ($module->{name} eq "GPIO") {
			for my $gpio_name (keys %{$self->gpios()}) {
				my $gpio = $self->gpios()->{$gpio_name};
				my $gpio_addr = $module->{regs}->{PIN}->{start} + ($gpio->{id} * $module->{regs}->{PIN}->{step});
				$alt_names->{$gpio_addr} = "GPIO_PIN".$gpio->{id}."_".($gpio->{alias} ? $gpio->{name}."_".$gpio->{alias} : $gpio->{name});
			}
		}
		
		if ($module->{name} eq "VIC") {
			for my $id (@{$self->getModuleNames()}) {
				my $other_module = $self->{modules}->{$id};
				for my $irq_name (keys %{$other_module->{irqs}}) {
					my $irq_num = $other_module->{irqs}->{$irq_name};
					my $irq_con_addr = $module->{regs}->{CON}->{start} + ($irq_num * $module->{regs}->{CON}->{step});
					$alt_names->{$irq_con_addr} = "IRQ_CON".$irq_num."_".$other_module->{name}.($irq_name ? "_".$irq_name : "");
				}
			}
		}
		
		for my $irq_name (keys %{$module->{irqs}}) {
			$self->{id2irq}->{$module->{irqs}->{$irq_name}} = $module->{name}.($irq_name ? "_".$irq_name : "");
		}
		
		for my $place (@$placement) {
			if ($place->{region}) {
				push @{$self->{regions}}, {
					name	=> $module->{name}."_".$place->{name},
					start	=> $place->{address},
					end		=> $place->{address} + $place->{region}->{size},
				};
				next;
			}

			my $reg_name = $module->{name}."_".$place->{name};
			$reg_name = $alt_names->{$place->{offset}} if $place->{reg}->{step} && exists $alt_names->{$place->{offset}};
			my $owner = $owners{$place->{address}} //= $module->{name};
			die sprintf("%s: %s and %s share the address 0x%X", $self->{name}, $owner, $reg_name, $place->{address})
				if $owner ne $module->{name};
			$self->{addr2reg}->{$place->{address}} = {
				name		=> $reg_name,
				fields		=> $place->{reg}->{fields}
			};
		}
	}
}

sub dumpReg {
	my ($self, $addr, $value) = @_;
	
	$self->buildRegIndex() if !$self->{addr2reg};
	
	if (exists $self->{addr2reg}->{$addr}) {
		my $reg = $self->{addr2reg}->{$addr};
		
		my @bitmap;
		
		if (%{$reg->{fields}}) {
			my $known = 0;
			for my $field (sort { $a->{start} <=> $b->{start} } values %{$reg->{fields}}) {
				$known |= $field->{mask};
				
				my $val = ($value & $field->{mask}) >> $field->{start};
				if ($field->{size} == 1 && !exists $field->{value2name}->{$val}) {
					if (($value & $field->{mask})) {
						push @bitmap, $field->{name};
					}
				} else {
					if (exists $field->{value2name}->{$val}) {
						push @bitmap, $field->{name}."(".$field->{value2name}->{$val}.")";
					} else {
						push @bitmap, $field->{name}."(".sprintf("0x%02X", $val).")";
					}
				}
			}
			
			my $unknown = ($value & ~$known);
			if ($unknown) {
				for (my $i = 0; $i < 32; $i++) {
					if (($unknown & (1 << $i))) {
						push @bitmap, "UNK_$i";
					}
				}
			}
		} elsif ($reg->{name} eq "VIC_IRQ_CURRENT" || $reg->{name} eq "VIC_FIQ_CURRENT") {
			if (exists $self->{id2irq}->{$value}) {
				push @bitmap, "NUM(".sprintf("0x%02X", $value).")=".$self->{id2irq}->{$value};
			} else {
				push @bitmap, "NUM(".sprintf("0x%02X", $value).")";
			}
		}
		
		return "(".$reg->{name}.")".(@bitmap ? ": ".join(" | ", @bitmap) : "");
	} else {
		for my $region (@{$self->{regions}}) {
			if ($addr >= $region->{start} && $addr < $region->{end}) {
				my $offset = $addr - $region->{start};
				return "(".$region->{name}.($offset ? sprintf("+0x%X", $offset) : "").")";
			}
		}

		for my $module (grep { $_->{base} } values %{$self->{modules}}) {
			if ($addr >= $module->{base} && $addr <= $module->{base} + $module->{size}) {
				return "(".$module->{name}."_*)";
				last;
			}
		}
	}
	
	return undef;
}

sub loadPinout {
	my ($self, $package) = @_;
	die "Duplicate pinout: $package" if exists $self->{pinouts}->{$package};
	my $file = getDataDir()."/hw/pinout/$self->{name}-$package.cfg";
	open my $fp, "<", $file or die "open($file): $!";

	my %rows;
	my %balls;
	my %pinout;
	my $group;
	while (my $line = <$fp>) {
		next if $line =~ /^\s*(?:\/\/|#|$)/;
		if ($line =~ /^\.row\s+([A-Z]+)\s+([X.]+)\s*$/) {
			die "$file:$.: duplicate row $1" if exists $rows{$1};
			$rows{$1} = $2;
			next;
		}

		if ($line =~ /^\.group\s+([A-Z][A-Z0-9_]*)\s*$/) {
			$group = $1;
			next;
		}

		my ($name, $ball, $row, $column, $gpio_optional) =
			$line =~ /^\.ball\s+([\w:\[\]-]+)\s+(([A-Z]+)([1-9][0-9]*))(?:\s+(-))?\s*$/;
		die "$file:$.: invalid pinout entry: $line" unless defined $ball;
		die "$file:$.: invalid ball $ball for $name" unless exists $rows{$row}
			&& $column <= length($rows{$row}) && substr($rows{$row}, $column - 1, 1) eq "X";
		die "$file:$.: duplicate ball $ball for $balls{$ball} and $name" if exists $balls{$ball};
		die "$file:$.: missing group for $name" unless defined $group;
		my $pin = $pinout{$name} //= {group => $group, balls => []};
		die "$file:$.: conflicting groups for $name: $pin->{group} and $group" if $pin->{group} ne $group;
		$balls{$ball} = $name;
		push @{$pin->{balls}}, $ball;

		my $gpio = $self->{gpios}->{$name};
		if ($gpio) {
			$gpio->{group} //= $group;
			die "$file:$.: conflicting GPIO groups for $name" if $gpio->{group} ne $group;
		} elsif (!$gpio_optional && !$warned_unmapped_balls{$file}{$name}++) {
			warn "$file:$.: warning: no matching GPIO for $name ($ball)\n";
		}
	}
	close $fp;
	$self->{pinouts}->{$package} = \%pinout;
}

sub gpioAltGroup {
	my ($module, $signal) = @_;
	return "USART" if $module =~ /^USART\d+$/;
	return "CAPCOM" if $module =~ /^CAPCOM\d+$/;
	return "I2S" if $module eq "DSP" && $signal =~ /^I2S\d+_/;
	return "CLOCK" if $module eq "CGU" && $signal =~ /^CLK/;
	return "DEBUG" if $module eq "GPIO" && $signal =~ /^MON/;
	return "RF" if $module eq "TPU" && $signal =~ /^RF/;
	return "EXTI" if $module eq "SCU" && $signal =~ /^EXTI/;
	return $module;
}

sub loadCPU {
	my ($self, $cpu) = @_;
	
	if ($cpu eq "generic") {
		$self->{name} = $cpu;
		$self->{available_modules} = [];
		return;
	}
	
	my ($file) = grep { basename($_, '.cfg') eq $cpu } getCpuFiles();
	die "Unknown CPU: $cpu" if !$file;
	$self->{family} = basename(dirname($file));
	my @packages;
	
	$self->{name} = $cpu;
	$self->{available_modules} = [];
	$self->{available_dsp_modules} = [];
	
	open my $fp, "<$file" or die("open($file): $!");
	while (my $line = <$fp>) {
		$line = cleanConfigLine($line);
		next if !length($line);
		
		if ($line =~ /^\.dsp_rom_version/) {
			my ($key, $version) = split("\t", $line);
			die "Invalid DSP ROM version: $line" if !defined($version);
			$self->{dsp_rom_version} = parseAnyInt($version);
		} elsif ($line =~ /^\.dsp_hardware_version/) {
			my ($key, $version) = split("\t", $line);
			die "Invalid DSP hardware version: $line" if !defined($version);
			$self->{dsp_hardware_version} = parseAnyInt($version);
		} elsif ($line =~ /^\.(width|cpu|cpu_extensions|icache|chip_id|default_rev|default_uid|sram|sram_mirrors|xbus_ram|brom)\s+(.+)$/) {
			die "Duplicate .$1: $line" if exists $self->{soc}->{$1};
			$self->{soc}->{$1} = [split(/\s+/, $2)];
		} elsif ($line =~ /^\.irq_controller\s+(\w+)\s+(\S+)$/) {
			$self->{irq_controllers}->{$1} = parseAnyInt($2);
		} elsif ($line =~ /^\.multi\s+(\S+)$/) {
			$self->{multi_blocks}->{$1} = 1;
		} elsif ($line =~ /^\.(connect|clock|link|mmio|kernel|register|constant|property|window|xbus_window|qemu)\s+(.+)$/) {
			push @{$self->{soc_wiring}->{$1}}, [split(/\s+/, $2)];
		} elsif ($line =~ /^\.irq_count/) {
			my ($key, $count) = split("\t", $line);
			$self->{irq_count} = parseAnyInt($count);
		} elsif ($line =~ /^\.dma/) {
			my ($key, $module, $channel, $bus, $request, $sel) = split("\t", $line);
			push @{$self->{dma}->{$module}}, {
				channel	=> $channel,
				bus		=> $bus,
				request	=> parseAnyInt($request),
				sel	=> parseAnyInt($sel)
			};
		} elsif ($line =~ /^\.signal/) {
			my ($key, $block, $subgroup, $name, $value) = split(/\t+/, $line);
			die "Invalid monitor signal: $line" if !defined($value);
			push @{$self->{monitor_signals}}, {
				block		=> $block,
				subgroup	=> $subgroup,
				name		=> $name,
				value		=> parseAnyInt($value),
			};
		} elsif ($line =~ /^\.pinout\b/) {
			die "Invalid pinout: $line" unless $line =~ /^\.pinout\s+([a-z0-9-]+)$/;
			push @packages, $1;
		} elsif ($line =~ /^\.dedicated_pin\b/) {
			die "Invalid dedicated pin: $line" unless $line =~ /^\.dedicated_pin\s+(\w+)\s+(\w+:\w+(?:,\w+:\w+)*)\s*$/;
			$self->{dedicated_pins}->{$1} = $2;
		} elsif ($line =~ /^\.pad\t/) {
			my ($key, $name, $ball, $mux, $pulldown, $pull, @modes) = split(/\t+/, $line);
			die "Invalid pad: $line" if !@modes || $name !~ /^\w+$/ || $pull !~ /^(-|P[DU]\d+)$/;
			my @parsed;
			for my $mode (@modes) {
				die "Invalid pad mode: $mode"
					unless $mode =~ /^(\d+)=(LOW|Z|-|([^:]+):([IOZ\/]+)(?::([01]))?)$/;
				push @parsed, {
					value		=> int($1),
					kind		=> $3 ? "signal" : { LOW => "low", Z => "z", "-" => "reserved" }->{$2},
					signal		=> $3,
					type		=> $4,
					deselected	=> $5,
				};
			}
			push @{$self->{pads}}, {
				name		=> $name,
				ball		=> $ball,
				mux			=> $mux eq "-" ? undef : $mux,
				pulldown	=> $pulldown eq "-" ? undef : $pulldown,
				pull		=> $pull eq "-" ? undef : $pull,
				modes		=> \@parsed,
			};
		} elsif ($line =~ /^\.pad_signal\b/) {
			die "Invalid pad signal: $line" unless $line =~ /^\.pad_signal\s+(\S+)\s+(\w+:\w+)\s*$/;
			$self->{pad_signals}->{$1} = $2;
		} elsif ($line =~ /^\.gpio/) {
			my ($key, $name, $id, $alt_list) = split("\t", $line);
			$self->{gpios}->{$name} = {
				id		=> parseAnyInt($id),
				name	=> $name,
				reset	=> undef,
				pull	=> undef,
				group	=> undef,
				alias	=> undef,
				mode	=> "none",
				value	=> undef,
				alt		=> [{id => 0, group => "GPIO", name => "GPIO", flags => "IO"}]
			};
			
			if ($alt_list) {
				for my $alt (split(/\s*,\s*/, $alt_list)) {
					if ($alt =~ /^RESET=(0x[0-9A-F]+)$/i) {
						my $reset = $1;
						$self->{gpios}->{$name}->{reset} = parseAnyInt($reset);
					} elsif ($alt =~ /^PULL=(pullup|pulldown)$/) {
						$self->{gpios}->{$name}->{pull} = $1;
					} elsif ($alt =~ /^ALT(\d+)_(I|O|IO)S=(\w+):(\w+)$/i) {
						push @{$self->{gpios}->{$name}->{alt}}, {
							id		=> int($1) + 1,
							group	=> gpioAltGroup($3, $4),
							name	=> "$3:$4",
							flags	=> $2
						};
					} else {
						die "Invalid ALT: $alt";
					}
				}
			}
		} else {
			my ($name, $addr, $type, $id, $clock, $bus, $irqs) = split("\t", $line);
			
			push @{$self->{available_modules}}, {
				id		=> $type eq 'IP' ? $id : parseAnyInt($id),
				type	=> $type,
				base	=> $addr eq '-' ? undef : parseAnyInt($addr),
				name	=> $name,
				clock	=> $clock eq "-" ? undef : $clock,
				bus		=> $bus eq "-" ? undef : $bus,
				irqs	=> $irqs ? [split(/\s*,\s*/, $irqs)] : []
			};
		}
	}
	close $fp;
	
	$self->loadPinout($_) for @packages;
	$_->{group} //= "GPIO" for values %{$self->{gpios}};
	$self->loadModules();
	$self->loadDsp() if defined($self->{dsp_hardware_version});
	$self->loadDspModules();
}

# A line of a .cfg file without comments and with single tabs between fields; empty when nothing is left.
sub cleanConfigLine {
	my ($line) = @_;
	return "" if $line =~ /^\s*(\/\/|#)/;
	$line =~ s/\/\*.*?\*\///sig;
	$line =~ s/[\t]+/\t/g;
	$line =~ s/^\s+|\s+$//g;
	return $line;
}

# The DSP is described in dsp/<family>/<hardware version>.cfg: its memory map, where its peripherals sit and how they are
# wired.
sub loadDsp {
	my ($self) = @_;
	my $version = sprintf("%04X", $self->{dsp_hardware_version});
	my @files = glob(getDataDir()."/dsp/*/$version.cfg");
	die "Expected one DSP description for hardware version $version, found ".scalar(@files) if @files != 1;
	my $file = $files[0];
	$self->{dsp_family} = basename(dirname($file));

	open my $fp, "<", $file or die "open($file): $!";
	while (my $line = <$fp>) {
		$line = cleanConfigLine($line);
		next if !length($line);

		if ($line =~ /^\.dsp_memory/) {
			my ($key, $space, $name, $base, $size, $type, $page, $wait, $bits, $period) = split("\t", $line);
			die "Invalid DSP memory: $line" if !defined($page);
			push @{$self->{dsp_memory}}, {
				space		=> $space,
				name		=> $name,
				base		=> parseAnyInt($base),
				size		=> parseAnyInt($size),
				type		=> $type,
				page		=> $page eq '-' ? undef : parseAnyInt($page),
				wait		=> parseAnyInt($wait // 0),
				bits		=> parseAnyInt($bits // 16),
				period		=> parseAnyInt($period // 0),
			};
		} elsif ($line =~ /^\.dsp_module/) {
			my ($key, $name, $base, $definition, $clock, $ram) = split("\t", $line);
			die "Invalid DSP module: $line" if !defined($definition);
			push @{$self->{available_dsp_modules}}, {
				name		=> $name,
				base		=> parseAnyInt($base),
				definition	=> $definition,
				clock		=> $clock,
				ram			=> ($ram // "-") eq "-" ? undef : $ram,
			};
		} elsif ($line =~ /^\.(connect|clock|link|property|external)\s+(.+)$/) {
			push @{$self->{dsp_wiring}->{$1}}, [split(/\s+/, $2)];
		} else {
			die "Unexpected line in $file: $line";
		}
	}
	close $fp;
}

sub loadDspModules {
	my ($self) = @_;
	my $path = getDataDir().'/'.$DSP_IP_PATH;

	for my $def (@{$self->{available_dsp_modules}}) {
		die "Invalid DSP module definition: $def->{definition}"
			if $def->{definition} !~ /^[A-Z][A-Z0-9_]*(?:v[0-9]+)?$/;
		die "Duplicate DSP module: $def->{name}" if exists $self->{dsp_modules}->{$def->{name}};

		my $module = $self->parseModule("$path/$def->{definition}.cfg", 0, 1);
		$module->{base_name} = $module->{name};
		$module->{base} = $def->{base};
		$module->{name} = $def->{name};
		$module->{definition} = $def->{definition};
		$module->{clock} = $def->{clock};
		$module->{ram} = $def->{ram};
		$self->{dsp_modules}->{$def->{name}} = $module;
	}
}

sub findModuleDef {
	my ($self, $def, $module) = @_;
	
	return $def->{id} eq $module->{block} if $def->{type} eq 'IP';
	return 0 if $def->{type} ne $module->{type};
	
	if ($def->{type} eq 'IFX') {
		return 1 if grep { $def->{id} == $_ } @{$module->{ids}};
		return 0;
	} elsif ($def->{type} eq 'AMBA') {
		return ($def->{id} & 0xFFF) == $module->{id};
	} else {
		die "Invalid type: ".$def->{type};
	}
	
	return 0;
}

sub getModuleNames {
	my ($self) = @_;
	return [sort { ($self->{modules}->{$a}->{base} // 0) <=> ($self->{modules}->{$b}->{base} // 0) || $a cmp $b } keys %{$self->{modules}}];
}

# SoC module descriptions of all IP vendors in ip/ except the DSP peripherals, as one list ordered by file name.
sub getModuleFiles {
	my @files = grep { !m{/\Q$COMMON_REGS_PATH\E$} && !m{/\Q$DSP_IP_PATH\E/} } glob(getDataDir().'/ip/{*,*/*}/*.cfg');
	return sort { basename($a) cmp basename($b) } @files;
}

sub getAllModules {
	my ($self) = @_;
	return [map { $self->parseModule($_) } getModuleFiles()];
}

sub getAllPeripherals {
	my ($self) = @_;

	my $path = getDataDir().'/chip';
	my @dirs = ($path);
	my @files;
	while (my $dir = shift @dirs) {
		opendir my $fp, $dir or die "opendir($dir): $!";
		my @entries = sort readdir $fp;
		closedir $fp;

		for my $file (@entries) {
			next if $file eq '.' || $file eq '..';

			my $file_path = "$dir/$file";
			if (-d $file_path) {
				push @dirs, $file_path;
			} elsif (-f $file_path && $file =~ /\.cfg$/i) {
				push @files, $file_path;
			}
		}
	}

	my $peripherals = [];
	my %ids;
	for my $file_path (sort { basename($a) cmp basename($b) || $a cmp $b } @files) {
		my $file = basename($file_path);
		die "Invalid peripheral file name: $file" if $file !~ /^([A-Z][A-Z0-9_]*)\.cfg$/;

		my $id = $1;
		die "Duplicate peripheral ID: $id" if $ids{$id}++;

		my $peripheral = $self->parseModule($file_path);
		die "Invalid peripheral name in $file" if !defined $peripheral->{name} || $peripheral->{name} !~ /^[a-z][a-z0-9_]*$/;
		$peripheral->{id} = $id;
		($peripheral->{relative_path} = $file_path) =~ s/^\Q$path\/\E//;
		push @$peripherals, $peripheral;
	}

	return $peripherals;
}

sub loadModules {
	my ($self) = @_;
	
	return if ($self->{name} eq "generic");
	
	my $uniq_modules_ids = {};

	for my $file (reverse getModuleFiles()) {
		my $module = $self->parseModule($file);
		($module->{block} = $file) =~ s{^.*/ip/(.+)\.cfg$}{$1};
		
		for my $id (@{$module->{ids}}) {
			die sprintf("Module %s:%08X already defined", $module->{type}, $id)
				if exists $uniq_modules_ids->{$module->{type}.":$id"};
			$uniq_modules_ids->{$module->{type}.":".$id} = 1;
		}
		
		for my $def (@{$self->{available_modules}}) {
			if ($self->findModuleDef($def, $module)) {
				my $new_module = dclone($module);
				$new_module->{id} = $def->{id};
				$new_module->{base_name} = $new_module->{name};
				$new_module->{type} = $def->{type};
				$new_module->{base} = $def->{base};
				$new_module->{name} = $def->{name};
				$new_module->{clock} = $def->{clock};
				$new_module->{bus} = $def->{bus};
				
				if (@{$def->{irqs}} && $def->{irqs}->[0] ne "-") {
					if (scalar(@{$def->{irqs}}) != scalar(@{$new_module->{irqs_needed}})) {
						die sprintf("Module %s required %d irqs, but specified %d", $def->{name}, scalar(@{$new_module->{irqs_needed}}), scalar(@{$def->{irqs}}));
					}
					
					my $irq_num = 0;
					for my $irq (@{$def->{irqs}}) {
						if ($irq ne "-") {
							die sprintf("Module %s has a connected irq after an unconnected one", $def->{name})
								if $irq_num != scalar(keys %{$new_module->{irqs}});
							my $irq_name = $new_module->{irqs_needed}->[$irq_num];
							if ($irq =~ /^(\w+):(\d+)$/) {
								die "$self->{name}: unknown interrupt controller in $def->{name}: $irq"
									if !exists $self->{irq_controllers}->{$1};
								$new_module->{irq_lines}->{$irq_name} = { controller => $1, line => int($2) };
								$irq = $self->{irq_controllers}->{$1} + $2;
							}
							$new_module->{irqs}->{$irq_name} = $irq;
						}
						$irq_num++;
					}
				}

				$self->{modules}->{$def->{name}} = $new_module;
			}
		}
	}

	for my $register (@{$self->{soc_wiring}->{register} // []}) {
		die "$self->{name}: .register names an unknown module: @$register" if !exists $self->{modules}->{$register->[0]};
	}

	for my $qemu (@{$self->{soc_wiring}->{qemu} // []}) {
		my ($name, $model) = @$qemu;
		die "$self->{name}: invalid .qemu: @$qemu" if !defined($model) || !exists $self->{modules}->{$name};
		$self->{modules}->{$name}->{qemu} = $model eq "-" ? undef : $model;
	}

	die "$self->{name}: .width is required" if !$self->{soc}->{width};
	my $soc_width = $self->{soc}->{width}->[0];
	for my $module (values %{$self->{modules}}) {
		$module->{width} //= $soc_width;
		$module->{access} //= $soc_width;
		$self->splitRegisters($module);
		checkModuleWidth($module);
		$module->{width} = min($module->{width}, $soc_width);
	}

	# A block with several instances, or one the SoC marks with .multi, gets register macros that take the base.
	my %instances;
	$instances{$_->{block}}++ for values %{$self->{modules}};
	for my $block (keys %{$self->{multi_blocks} // {}}) {
		die "$self->{name}: .multi names a block without an instance: $block" if !$instances{$block};
	}
	for my $module (values %{$self->{modules}}) {
		$module->{multi} = $instances{$module->{block}} > 1 || $self->{multi_blocks}->{$module->{block}} ? 1 : 0;
	}
}

# With the 16-bit access a 32-bit register is two registers.
# The SoC places them with .register as <register>_LO and <register>_HI.
# The remaining fields above bit 15 are out of reach and get no macros.
sub splitRegisters {
	my ($self, $module) = @_;
	my $access = $module->{access};
	return if $access != 16;

	for my $register (grep { $_->[0] eq $module->{name} } @{$self->{soc_wiring}->{register} // []}) {
		my $name = $register->[1];
		next if exists $module->{regs}->{$name} || $name !~ /^(\w+)_(?:LO|HI)$/;
		my $reg = delete $module->{regs}->{$1} or next;
		$module->{regs}->{"$reg->{name}_LO"} = getRegisterHalf($reg, "LO", 0);
		$module->{regs}->{"$reg->{name}_HI"} = getRegisterHalf($reg, "HI", 16);
	}

	for my $reg (values %{$module->{regs}}) {
		delete @{$reg->{fields}}{grep { $reg->{fields}->{$_}->{start} >= $access } keys %{$reg->{fields}}};
	}
}

sub getRegisterHalf {
	my ($reg, $suffix, $first_bit) = @_;
	my $half = dclone($reg);
	$half->{name} .= "_$suffix";
	$_ += $first_bit / 8 for @$half{qw(start end)};

	for my $field (values %{$half->{fields}}) {
		if ($field->{start} < $first_bit || $field->{start} >= $first_bit + 16) {
			delete $half->{fields}->{$field->{name}};
			next;
		}
		$field->{start} -= $first_bit;
		$field->{mask} >>= $first_bit;
	}
	return $half;
}

# Infineon modules report their bus width in the ID: class 0xC0 is a 32-bit module, the others are 16-bit.
# Every register must be reachable with the access width of the headers.
sub checkModuleWidth {
	my ($module) = @_;
	my $access_bytes = $module->{access} / 8;

	if ($module->{type} eq 'IFX') {
		my $id_width = (($module->{id} >> 8) & 0xFF) == 0xC0 ? 32 : 16;
		die sprintf("%s: .width %d does not match ID %08X", $module->{name}, $module->{width}, $module->{id})
			if $module->{width} != $id_width;
	}
	for my $reg (values %{$module->{regs}}) {
		die sprintf("%s: register %s at 0x%X is not aligned to the %d-bit access", $module->{name}, $reg->{name}, $reg->{start}, $module->{access})
			if $reg->{start} % $access_bytes || $reg->{step} % $access_bytes;
		for my $field (values %{$reg->{fields}}) {
			die sprintf("%s: field %s.%s does not fit the %d-bit access", $module->{name}, $reg->{name}, $field->{name}, $module->{access})
				if $field->{start} + $field->{size} > $module->{access};
		}
	}
}

sub loadCommonRegs {
	my ($self) = @_;
	my $tmp_module = $self->parseModule(getDataDir().'/'.$COMMON_REGS_PATH, 1);
	return $tmp_module->{regs};
}

sub parseModule {
	my ($self, $file, $is_common_data, $register_size) = @_;
	$register_size = 4 if !defined($register_size);
	
	my $module = {
		ids			=> [],
		type		=> '',
		qemu		=> undef,
		regs		=> {},
		regions		=> {},
		size		=> 0,
		irqs		=> {},
		irqs_needed	=> [],
		gpio_lines	=> [],
	};
	
	my $current_field;
	my $current_reg;
	
	my $default_enum_format = '{reg}_{field}_{value}';
	my $default_field_format = '{reg}_{field}';
	
	my $current_enum_format = $default_enum_format;
	my $current_field_format = $default_field_format;
	
	my $n = 0;
	
	open my $fp, "<$file" or die("open($file): $!");
	while (my $line = <$fp>) {
		next if $line =~ /^\s*(\/\/|#)/;
		
		# Replace comments
		$line =~ s/\/\*.*?\*\///sig;
		
		my $level = -1;
		$level = length($1) if ($line =~ /^([\t]*)/);
		
		# Normalize spaces
		$line =~ s/[\t]+/\t/g;
		$line =~ s/^\s+|\s+$//g;
		
		next if !length($line);
		
		if ($level == 0) {
			if ($line =~ /^\.([\w\d_-]+)\s*(.*?)?$/i) {
				my $key = $1;
				my $value = $2;
				
				die "Unexpected .$key in common data" if $is_common_data;
				
				if ($key eq 'field_format') {
					$current_field_format = $value;
				} elsif ($key eq 'enum_format') {
					$current_enum_format = $value;
				} elsif ($key eq 'region') {
					my @parts = split(/\s+/, $value);
					die "Invalid region: '$line'" if @parts < 3 || @parts > 4;
					my ($name, $start, $end, $element_size) = @parts;
					die "Invalid region name: '$line'" if $name !~ /^[A-Z][A-Z0-9_]*$/;

					$start = parseAnyInt($start);
					$end = parseAnyInt($end);
					die "Invalid region bounds: '$line'" if $start >= $end;

					if (defined($element_size)) {
						$element_size = parseAnyInt($element_size);
						die "Invalid region element size: '$line'"
							if $element_size != 1 && $element_size != 2 && $element_size != 4;
						die "Unaligned region: '$line'"
							if ($start % $element_size) != 0 || (($end - $start) % $element_size) != 0;
					}

					die "Duplicate region: $name" if exists $module->{regions}->{$name};
					for my $region (values %{$module->{regions}}) {
						die "Overlapping region: '$line'" if $start < $region->{end} && $end > $region->{start};
					}
					$module->{regions}->{$name} = {
						name			=> $name,
						start			=> $start,
						end				=> $end,
						size			=> $end - $start,
						element_size	=> $element_size,
					};
				} elsif ($key eq 'irq') {
					push @{$module->{irqs_needed}}, $value || "";
				} elsif ($key eq 'gpio') {
					my ($gpio_line, $gpio_pull) = split(/\s+/, $value || "");
					die("Invalid GPIO line pull: '$line'") if defined($gpio_pull) && $gpio_pull !~ /^(pullup|pulldown)$/;
					push @{$module->{gpio_lines}}, $gpio_line;
					$module->{gpio_line_pulls}->{$gpio_line} = $gpio_pull if defined($gpio_pull);
				} else {
					if ($key eq "type" || $key eq "name" || $key eq "descr" || $key eq "qemu" || $key eq "qemu_dir" || $key eq "qemu_file") {
						$module->{$key} = $value;
					} elsif ($key eq "id") {
						$module->{ids} = [map { parseAnyInt($_) } split(/\s*,\s*/, $value)];
					} elsif ($key eq "size" || $key eq "addr") {
						$module->{$key} = parseAnyInt($value);
					} elsif ($key eq "width" || $key eq "access") {
						die("Invalid .$key: '$line' in $file") if $value !~ /^(8|16|32)$/;
						$module->{$key} = $value;
					} else {
						die("Invalid: '$line'");
					}
				}
			} elsif ($line !~ /^\./) {
				my ($name, $addr, $step, $descr);
				my ($start, $end);
				
				if ($is_common_data) {
					($name, $descr) = split("\t", $line);
					$start = $n++;
				} else {
					($name, $addr, $step, $descr) = split("\t", $line);
					($start, $end) = split("-", $addr);
					
					if (!$end) {
						$descr = $step;
						$step = undef;
					}
				}
				
				$current_reg = {
					name			=> $name,
					start			=> parseAnyInt($start),
					end				=> parseAnyInt($end || $start),
					step			=> $end ? parseAnyInt($step || 4) : 0,
					descr			=> $descr,
					fields			=> {},
					enum_format		=> $current_enum_format,
					field_format	=> $current_field_format
				};
				
				$module->{size} = max($module->{size}, $current_reg->{end} + $register_size);
				
				$module->{regs}->{$name} = $current_reg;
				
				$current_enum_format = $default_enum_format;
				$current_field_format = $default_field_format;
			} else {
				die("Invalid: '$line'");
			}
		} elsif ($level == 1) {
			my ($name, $start, $size, $descr) = split("\t", $line);
			
			die("Invalid: '$line'") if !$current_reg;
			
			if ($name =~ /^\*(.*?)$/) {
				my $ref = $1;
				
				die "Unknown reference to common_regs.cfg:$name" if !exists $self->{common}->{$ref};
				
				for my $k (keys %{$self->{common}->{$ref}->{fields}}) {
					$current_reg->{fields}->{$k} = dclone($self->{common}->{$ref}->{fields}->{$k});
				}
				
				$current_reg->{common} = $ref;
				
				$current_reg->{descr} = $self->{common}->{$ref}->{descr} if !$current_reg->{descr};
				
				next;
			}
			
			$current_field = {
				name		=> $name,
				start		=> parseAnyInt($start),
				size		=> parseAnyInt($size),
				descr		=> $descr || "",
				values		=> {},
				value2name	=> {},
				value2descr	=> {},
			};
			
			$current_field->{mask} = ((1 << $current_field->{size}) - 1) << $current_field->{start};
			
			$current_reg->{fields}->{$name} = $current_field;
		} elsif ($level == 2) {
			my ($enum, $descr) = split("\t", $line);
			my ($name, $value) = split("=", $enum);
			
			die("Invalid: '$line'") if !$current_field;
			
			$current_field->{values}->{$name} = parseAnyInt($value);
			$current_field->{value2name}->{parseAnyInt($value)} = $name;
			$current_field->{value2descr}->{parseAnyInt($value)} = $descr;
		} else {
			die("Invalid: '$line' [level=$level]");
		}
	}
	close $fp;
	
	if ($module->{type} eq "AMBA") {
		die Dumper($module) if scalar(@{$module->{ids}}) != 1;
		$module->{id} = $module->{ids}->[0];
	}

	return $module;
}

1;
